#!/usr/bin/env python3
"""Assemble and smoke-test a local, relocatable WinBridge runtime."""

import argparse
import bz2
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile


def dependencies(file):
    lines = subprocess.check_output(['otool', '-L', file], text=True).splitlines()
    # otool lists a dylib's own install name before its dependencies.
    for line in lines[2 if file.suffix == '.dylib' else 1:]:
        name = line.strip().split(' (compatibility version')[0]
        if not name.startswith(('/System/Library/', '/usr/lib/')):
            yield Path(name)


def install_binaries(root, out, qemu):
    source = root / 'src'
    stage = root / 'stage'
    build = root / 'build-qemu-tcg'
    images = {
        'bin/qemu-system-aarch64': qemu,
        'bin/qemu-img': build / 'qemu-img',
        'libexec/virgl_render_server': stage / 'libexec/virgl_render_server',
    }
    for library in ['libdxmt-native.dylib', 'libepoxy.0.dylib',
                    'libvirglrenderer.1.dylib', 'libEGL.dylib', 'libGLESv2.dylib']:
        images[f'lib/{library}'] = stage / 'lib' / library

    # Resolve the dependency closure before rewriting any install names.
    pending = list(images)
    while pending:
        relative = pending.pop()
        binary = images[relative]
        target = out / relative
        target.parent.mkdir(exist_ok=True)
        shutil.copyfile(binary, target)
        target.chmod(0o700)
        changes = []
        if binary.suffix == '.dylib':
            changes.extend(['-id', '@rpath/' + binary.name])
        for path in dependencies(binary):
            if path.parent != stage / 'lib' and not path.is_relative_to('/opt/homebrew'):
                raise RuntimeError(f'unexpected dependency {path} of {binary}')
            key = 'lib/' + path.name
            if key not in images:
                images[key] = path
                pending.append(key)
            if not path.samefile(images[key]):
                raise RuntimeError(f'different libraries share the name {path.name}')
            changes.extend(['-change', path, '@loader_path/../' + key])
        if changes:
            subprocess.run(['install_name_tool', *changes, target], check=True)
        sign = ['codesign', '--force', '--sign', '-']
        if relative == 'bin/qemu-system-aarch64':
            sign += ['--entitlements', source / 'qemu/accel/hvf/entitlements.plist']
        subprocess.run([*sign, target], check=True)
        subprocess.run(['codesign', '--verify', target], check=True)

    for relative in images:
        for dep in dependencies(out / relative):
            if not str(dep).startswith('@loader_path/../lib/') or not (out / 'lib' / dep.name).is_file():
                raise RuntimeError(f'non-relocatable dependency {dep} in {relative}')
    return images


def firmware(root, out):
    bios = root / 'src/qemu/pc-bios'
    data = out / 'share/qemu'
    data.mkdir(parents=True)
    for suffix in ['', '-secure']:
        code = 'edk2-aarch64' + suffix + '-code.fd'
        variables = 'edk2-arm' + suffix + '-vars.fd'
        # In this release, the variable store is QCOW2 inside bzip2, unlike the
        # raw code image. Both pflash slots on the WinBridge side are raw.
        with bz2.open(bios / (code + '.bz2')) as src, (data / code).open('wb') as dest:
            shutil.copyfileobj(src, dest)
        with tempfile.NamedTemporaryFile(suffix='.qcow2') as tmp:
            with bz2.open(bios / (variables + '.bz2')) as src:
                shutil.copyfileobj(src, tmp)
            tmp.flush()
            subprocess.run([out / 'bin/qemu-img', 'convert', '-f', 'qcow2', '-O', 'raw',
                            tmp.name, data / variables], check=True)
        for file in [data / code, data / variables]:
            if file.stat().st_size != 64 * 1024**2:
                raise RuntimeError(f'unexpected firmware length: {file.name}')
    for rom in ['efi-virtio.rom', 'pxe-virtio.rom', 'vgabios-ramfb.bin', 'vgabios-virtio.bin']:
        shutil.copyfile(bios / rom, data / rom)


def notices(root, out, images):
    directory = out / 'share/licenses'
    directory.mkdir(parents=True)
    for rel in ['qemu/LICENSE', 'qemu/COPYING', 'qemu/COPYING.LIB', 'qemu/pc-bios/edk2-licenses.txt',
                'qemu/pc-bios/README', 'WebKit/Source/ThirdParty/ANGLE/LICENSE',
                'libepoxy/COPYING', 'virglrenderer/COPYING', 'dxmt/LICENSE', 'dxmt/COPYING.LIB',
                'dxmt/subprojects/directx-native/LICENSE', 'dxmt/include/native/directx/COPYING.MinGW-w64.txt',
                'virglrenderer/subprojects/directx-native/LICENSE', 'llvm/llvm/LICENSE.TXT']:
        shutil.copyfile(root / 'src' / rel, directory / rel.replace('/', '-'))
    for path in images.values():
        resolved = path.resolve()
        if not resolved.is_relative_to('/opt/homebrew/Cellar'):
            continue
        formula, version = resolved.parts[4:6]
        keg = Path('/opt/homebrew/Cellar') / formula / version
        for file in keg.iterdir():
            if file.is_file() and file.name.upper().startswith(('COPYING', 'LICENSE', 'LGPL', 'GPL', 'NOTICE')):
                shutil.copyfile(file, directory / f'{formula}-{file.name}')


def install(root, destination, qemu=None):
    if destination.exists() or destination.is_symlink():
        raise FileExistsError(f'{destination} already exists. Choose an empty destination path.')
    destination.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
    # Publish a complete new directory on the same filesystem. Never overwrite
    # a mapped executable or leave a half-built runtime selected in the GUI.
    with tempfile.TemporaryDirectory(prefix='.winbridge-', dir=destination.parent) as work:
        out = Path(work) / 'Runtime'
        out.mkdir(mode=0o700)
        images = install_binaries(root, out, qemu or root / 'build-qemu-tcg/qemu-system-aarch64')
        firmware(root, out)
        notices(root, out, images)
        smoke = [sys.executable, Path(__file__).with_name('smoke.py'), '--prefix', out]
        subprocess.run([*smoke, '--show'], check=True)
        subprocess.run([*smoke, '--metal'], check=True)
        out.rename(destination)
    print(f'Installed WinBridge runtime in {destination}')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('root', type=Path)
    parser.add_argument('destination', type=Path)
    options = parser.parse_args()
    os.umask(0o077)
    install(options.root.resolve(), options.destination.absolute())
