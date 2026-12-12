#!/usr/bin/env python3
"""Boot only UEFI in an isolated ARM VM and verify QMP, TPM and a live framebuffer."""

import argparse
import contextlib
import ctypes
import json
import os
from pathlib import Path
import shutil
import socket
import subprocess
import sys
import tempfile
import time


@contextlib.contextmanager
def running(argv, directory, env):
    process = subprocess.Popen(argv, cwd=directory, env=env, stdin=subprocess.DEVNULL,
                               stdout=sys.stderr)
    try:
        yield process
    finally:
        if process.poll() is None:
            process.terminate()
            try:
                process.wait(timeout=5)
            except subprocess.TimeoutExpired:
                process.kill()
                process.wait()


def await_socket(path, process):
    deadline = time.monotonic() + 15
    while process.poll() is None:
        if path.is_socket():
            return
        if time.monotonic() > deadline:
            raise RuntimeError(f"timed out waiting for {path.name}")
        time.sleep(0.05)
    raise RuntimeError(f"{process.args[0]} exited {process.returncode} during startup")


class QMP:
    def __init__(self, channel):
        self.channel = channel
        if 'QMP' not in self.read():
            raise RuntimeError('invalid QMP greeting')
        self.call('qmp_capabilities')

    def read(self):
        data = self.channel.readline(1 << 20)
        if not data:
            raise RuntimeError("QEMU closed its QMP socket")
        return json.loads(data)

    def call(self, method, **arguments):
        message = {'execute': method, 'arguments': arguments}
        self.channel.write(json.dumps(message).encode() + b'\n')
        self.channel.flush()
        while True:
            reply = self.read()
            if 'event' in reply:
                continue
            if 'error' in reply:
                raise RuntimeError(f"{method}: {reply['error']}")
            return reply['return']


def framebuffer(qmp, path):
    qmp.call('screendump', filename=str(path))
    with path.open('rb') as data:
        if data.readline().strip() != b'P6':
            raise RuntimeError("expected QEMU to return a color PPM")
        width, height = map(int, data.readline().split())
        if data.readline().strip() != b'255' or min(width, height) <= 0:
            raise RuntimeError("unsupported QEMU PPM header")
        pixels = data.read()
        if len(pixels) != width * height * 3:
            raise RuntimeError("truncated QEMU framebuffer")
        return (width, height, pixels)


def capture(qmp, root, initial, process=None):
    deadline = time.monotonic() + 25
    while time.monotonic() < deadline:
        if process is not None and process.poll() is not None:
            raise RuntimeError(f"QEMU exited {process.returncode} before UEFI finished booting")
        # QEMU's initial "guest has not initialized the display" bitmap is
        # already non-uniform. Require independent signs of boot and display.
        if b'UEFI Interactive Shell' in (root / 'serial.log').read_bytes():
            frame = framebuffer(qmp, root / 'uefi.ppm')
            width, height, pixels = frame
            if frame != initial and pixels != pixels[:3] * (width * height):
                return [width, height]
        time.sleep(0.3)
    raise RuntimeError("UEFI did not reach its shell with a live framebuffer")


def dxmt_check(path):
    """Ask the native DXMT library for the highest supported D3D11 hardware level."""
    library = ctypes.CDLL(str(path))
    if library.dxmt_native_abi_version() != 1:
        raise RuntimeError('DXMT and Neptune require matching directx-native ABI version 1')
    pointer, uint = ctypes.c_void_p, ctypes.c_uint32
    create = library.D3D11CreateDevice
    create.argtypes = [pointer, uint, pointer, uint, pointer, uint, uint,
                       pointer, ctypes.POINTER(uint), pointer]
    create.restype = ctypes.c_int32
    feature = uint()
    # D3D_DRIVER_TYPE_HARDWARE=1, D3D11_SDK_VERSION=7. Passing no device
    # or context out-pointer requests a capability check (S_FALSE = 1).
    levels = (uint * 2)(0xB100, 0xB000)
    hr = create(None, 1, None, 0, levels, len(levels), 7, None, ctypes.byref(feature), None)
    if hr != 1 or feature.value < 0xB000:
        raise RuntimeError(f'DXMT hardware device failed: HRESULT {hr:#x}, level {feature.value:#x}')
    return hex(feature.value)


def smoke(prefix, metal, show, root):
    prefix = prefix.expanduser().resolve()
    qemu = prefix / 'bin/qemu-system-aarch64'
    firmware = prefix / 'share/qemu'
    swtpm = shutil.which('swtpm')
    if not swtpm:
        raise RuntimeError('swtpm missing from PATH')
    env = dict(os.environ)
    level = None
    screen = 'virtio-ramfb'
    display = 'cocoa,zoom-to-fit=on,zoom-interpolation=on' if show else 'none'
    if metal:
        env.update(NPT_BACKEND='dxmt', ANGLE_DEFAULT_PLATFORM='metal',
                   DYLD_FALLBACK_LIBRARY_PATH=str(prefix / 'lib'),
                   RENDER_SERVER_EXEC_PATH=str(prefix / 'libexec/virgl_render_server'))
        screen = 'virtio-ramfb-gl,hostmem=8G,blob=true,neptune=true'
        display = 'cocoa,gl=es,zoom-to-fit=on,zoom-interpolation=on'
        for path in ['lib/libdxmt-native.dylib', 'libexec/virgl_render_server']:
            if not (prefix / path).is_file():
                raise RuntimeError(f"missing {path}")
        library = prefix / 'lib/libdxmt-native.dylib'
        for slot in ['D3D11', 'DXGI', 'D3D12']:
            env[f'NPT_{slot}_LIBRARY_PATH'] = str(library)
        level = dxmt_check(library)
    shutil.copyfile(firmware / 'edk2-arm-secure-vars.fd', root / 'vars.fd')
    # A relative filename keeps commas in the user's home directory out of QEMU options.
    (root / 'code.fd').symlink_to(firmware / 'edk2-aarch64-secure-code.fd')
    tpm = [swtpm, 'socket', '--tpm2', '--tpmstate', 'dir=.',
           '--ctrl', 'type=unixio,path=tpm.sock,mode=0600,terminate']
    # PPI exposes a small MMIO page that fails to map with 16 KiB HVF on M4
    # in upstream 11.1. The earlier UTM fork does not expose this option.
    properties = subprocess.check_output([qemu, '-device', 'tpm-tis-device,help'],
                                         text=True, stderr=subprocess.STDOUT)
    tpm_device = 'tpm-tis-device,tpmdev=t0'
    if 'ppi=' in properties:
        tpm_device += ',ppi=off'
    accelerator = 'hvf,ipa-granule-size=4096' if metal else 'hvf'
    vm = [str(qemu), '-name', 'WinBridge smoke', '-machine', 'virt,gic-version=3', '-accel', accelerator,
          '-cpu', 'host', '-m', '2048', '-smp', '2', '-nodefaults', '-nic', 'none',
          '-S', '-serial', 'file:serial.log',
          '-device', 'qemu-xhci,id=usb', '-device', 'usb-kbd,bus=usb.0',
          '-drive', 'if=pflash,unit=0,format=raw,readonly=on,file=code.fd',
          '-drive', 'if=pflash,unit=1,format=raw,file=vars.fd',
          '-chardev', 'socket,id=swtpm,path=tpm.sock',
          '-tpmdev', 'emulator,id=t0,chardev=swtpm', '-device', tpm_device,
          '-device', screen, '-display', display, '-qmp', 'unix:qmp.sock,server=on,wait=off']
    with contextlib.ExitStack() as stack:
        emulator = stack.enter_context(running(tpm, root, env))
        await_socket(root / 'tpm.sock', emulator)
        process = stack.enter_context(running(vm, root, env))
        await_socket(root / 'qmp.sock', process)
        sock = stack.enter_context(socket.socket(socket.AF_UNIX))
        sock.settimeout(12)
        sock.connect(str(root / 'qmp.sock'))
        qmp = QMP(stack.enter_context(sock.makefile('rwb')))
        initial = framebuffer(qmp, root / 'initial.ppm')
        qmp.call('cont')
        if not qmp.call('query-status')['running']:
            raise RuntimeError("VM is not running")
        devices = qmp.call('query-tpm')
        if not devices or devices[0]['id'] != 't0':
            raise RuntimeError("TPM is not attached")
        result = {'qemu': qmp.call('query-version')['qemu'], 'display': display,
                  'device': screen, 'tpm': devices[0]['model'],
                  'frameSize': capture(qmp, root, initial, process)}
        if metal:
            actual = qmp.call('query-display-options')
            if actual.get('type') != 'cocoa' or actual.get('gl') != 'es':
                raise RuntimeError(f'wrong display mode: {actual}')
            result['hostDXMTLevel'] = level
        qmp.call('quit')
        if process.wait(timeout=10):
            raise RuntimeError("QEMU failed to stop cleanly")
        return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--prefix', type=Path, help='QEMU prefix containing bin and share/qemu')
    parser.add_argument('--metal', action='store_true', help='test Neptune + Cocoa instead of RAMFB')
    parser.add_argument('--show', action='store_true', help='show the basic Cocoa window')
    args = parser.parse_args()
    default = Path.home() / 'Library/Application Support/WinBridge/Runtime'
    os.umask(0o077)
    with tempfile.TemporaryDirectory(prefix='wb-', dir='/private/tmp') as work:
        result = smoke(args.prefix or default, args.metal, args.show, Path(work))
    print(json.dumps(result))


if __name__ == '__main__':
    try:
        main()
    except (OSError, ValueError, AttributeError, RuntimeError, subprocess.SubprocessError) as failure:
        sys.exit(f"WinBridge smoke failed: {failure}")
