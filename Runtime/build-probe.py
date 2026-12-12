#!/usr/bin/env python3
"""Link a separate QEMU with the optional MotionProbe hooks using an existing build."""

import argparse
import os
from pathlib import Path
import shlex
import subprocess
import sys
import tempfile

from install import install


def build_probe(root, directory):
    build = root / 'build-qemu-tcg'
    ui = root / 'src/qemu/ui'
    generator = Path(__file__).resolve().parents[1] / 'Guest/Tests/instrument_cocoa.py'
    source = directory / 'cocoa.m'
    subprocess.run([sys.executable, generator, ui / 'cocoa.m', source], check=True)

    # The pinned Meson target links individual objects. Reuse its exact compile
    # and link flags, leaving both the source and the release objects untouched.
    target = 'qemu-system-aarch64-unsigned'
    obj = 'libcommon.a.p/ui_cocoa.m.o'
    commands = subprocess.check_output(['ninja', '-t', 'commands', target], cwd=build, text=True)
    steps = [shlex.split(line) for line in commands.splitlines() if obj in line]
    if len(steps) != 2:
        raise RuntimeError('Unsupported QEMU Ninja rules for Cocoa')
    compile_cmd, link_cmd = steps
    if (compile_cmd[-2:] != ['-c', '../src/qemu/ui/cocoa.m'] or
            compile_cmd[compile_cmd.index('-o') + 1] != obj or
            link_cmd[link_cmd.index('-o') + 1] != target or link_cmd.count(obj) != 1):
        raise RuntimeError('Unexpected QEMU compile or link command')
    binary = directory / 'qemu-system-aarch64'
    replacements = {obj: directory / 'cocoa.o', obj + '.d': directory / 'cocoa.o.d',
                    compile_cmd[-1]: source, target: binary}
    for cmd in [compile_cmd + [f'-I{ui}'], link_cmd]:
        subprocess.run([replacements.get(arg, arg) for arg in cmd], cwd=build, check=True)
    return binary


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('destination', type=Path, help='new directory for the diagnostic runtime')
    parser.add_argument('--build-dir', type=Path, default=os.environ.get(
        'WINBRIDGE_BUILD_DIR', str(Path.home() / 'Library/Caches/WinBridge/metal-v1')))
    args = parser.parse_args()
    root = args.build_dir.resolve()
    os.umask(0o077)
    with tempfile.TemporaryDirectory(dir=root, prefix='probe-') as work:
        binary = build_probe(root, Path(work))
        install(root, args.destination.absolute(), qemu=binary)


if __name__ == '__main__':
    main()
