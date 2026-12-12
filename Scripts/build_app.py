#!/usr/bin/env python3
"""Собрать WinBridge.app с CLI для Apple Silicon. Установка только по флагу --install."""

import argparse
import ctypes
import os
import platform
import plistlib
import shutil
import subprocess
import tempfile
from itertools import chain
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
APP = "WinBridge.app"
GUI = Path("Contents/MacOS/WinBridgeApp")
CLI = Path("Contents/Helpers/winbridge")
ICON = Path("Contents/Resources/WinBridge.icns")
INFO = Path("Contents/Info.plist")
FILES = {GUI, CLI, ICON, INFO, Path("Contents/_CodeSignature/CodeResources")}
CONTENTS = FILES | {p for file in FILES for p in file.parents}
BUNDLE = {
    "CFBundleIdentifier": "org.winbridge.app",
    "CFBundleName": "WinBridge",
    "CFBundleDisplayName": "WinBridge",
    "CFBundleExecutable": GUI.name,
    "CFBundleIconFile": ICON.name,
    "CFBundleInfoDictionaryVersion": "6.0",
    "CFBundlePackageType": "APPL",
    "CFBundleShortVersionString": "0.1.0",
    "CFBundleVersion": "1",
    "CFBundleDevelopmentRegion": "ru",
    "LSApplicationCategoryType": "public.app-category.utilities",
    "LSMinimumSystemVersion": "14.0",
    "NSHighResolutionCapable": True,
    "NSPrincipalClass": "NSApplication",
    "WinBridgePackageFormat": 1,
}


def verify(app):
    """Allow updates only for intact bundles produced by this packager."""
    message = f"Не удалось подтвердить сборку WinBridge. Оставляю без изменений {app}"
    if app.is_symlink() or not app.is_dir():
        raise ValueError(message)
    for path in chain([app], app.rglob("*")):
        relative = path.relative_to(app)
        if (
            path.is_symlink()
            or path.stat().st_uid != os.getuid()
            or relative not in CONTENTS
            or not (path.is_file() if relative in FILES else path.is_dir())
        ):
            raise ValueError(message)
    if not all((app / f).is_file() for f in FILES):
        raise ValueError(message)
    if not all(os.access(app / f, os.X_OK) for f in (GUI, CLI)):
        raise ValueError(message)
    with (app / INFO).open("rb") as stream:
        info = plistlib.load(stream)
    for key in ["CFBundleIdentifier", "CFBundleExecutable", "WinBridgePackageFormat"]:
        if not isinstance(info, dict) or info.get(key) != BUNDLE[key]:
            raise ValueError(message)
    check = subprocess.run(
        ["/usr/bin/codesign", "--verify", "--strict", "--deep", app],
        check=False,
        stderr=subprocess.PIPE,
        text=True,
    )
    if check.returncode:
        raise ValueError(f"{message}\n{check.stderr.strip()}")


def publish(staged, destination):
    """Publish on the same Mac volume without a delete-before-copy window."""
    verify(staged)
    exists = os.path.lexists(destination)
    if exists:
        verify(destination)
    # Darwin renamex_np(2). Swap an existing build or require a vacant name.
    rename = ctypes.CDLL(None, use_errno=True).renamex_np
    rename.argtypes = (ctypes.c_char_p, ctypes.c_char_p, ctypes.c_uint)
    swap, exclusive = 0x2, 0x4
    if rename(os.fsencode(staged), os.fsencode(destination), swap if exists else exclusive):
        error = ctypes.get_errno()
        raise OSError(error, os.strerror(error), destination)


def install(source, home):
    app = home / "Applications" / APP
    link = home / ".local/bin/winbridge"
    for directory in (app.parent, home / ".local", link.parent):
        if directory.is_symlink():
            raise ValueError(f"Каталог установки является символической ссылкой — {directory}")
    target = os.path.relpath(app / CLI, link.parent)
    exists = os.path.lexists(link)
    if exists and (
        not link.is_symlink() or link.lstat().st_uid != os.getuid() or os.readlink(link) != target
    ):
        raise ValueError(f"Путь CLI уже занят. Оставляю без изменений {link}")
    verify(source)
    if os.path.lexists(app):
        verify(app)
    app.parent.mkdir(parents=True, exist_ok=True)
    link.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix=".winbridge-", dir=app.parent) as tmp:
        staging = Path(tmp) / APP
        shutil.copytree(source, staging, copy_function=shutil.copy, symlinks=True)
        if not exists:
            link.symlink_to(target)
        try:
            publish(staging, app)
        except BaseException:
            if not exists and link.is_symlink() and os.readlink(link) == target:
                link.unlink()
            raise
    return app, link


def build(scratch):
    swift = [
        "/usr/bin/swift",
        "build",
        "-c",
        "release",
        "--arch",
        "arm64",
        "--scratch-path",
        scratch,
        "--disable-automatic-resolution",
        "-Xswiftc",
        "-file-prefix-map",
        "-Xswiftc",
        f"{ROOT}=.",
        "-Xswiftc",
        "-debug-prefix-map",
        "-Xswiftc",
        f"{ROOT}=.",
    ]
    subprocess.run(swift, cwd=ROOT, check=True)
    binaries = Path(
        subprocess.check_output([*swift, "--show-bin-path"], cwd=ROOT, text=True).strip()
    )
    target = ROOT / "dist" / APP
    if target.parent.is_symlink():
        raise ValueError("Укажите для сборки обычный каталог dist.")
    target.parent.mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(prefix=".winbridge-", dir=target.parent) as tmp:
        staging = Path(tmp) / APP
        for file in [GUI, CLI, ICON]:
            (staging / file).parent.mkdir(parents=True)
        for binary in [GUI, CLI]:
            subprocess.run(
                ["/usr/bin/strip", "-S", "-x", "-o", staging / binary, binaries / binary.name],
                check=True,
            )
        with (staging / INFO).open("xb") as out:
            plistlib.dump(BUNDLE, out)
        icons = Path(tmp) / "WinBridge.iconset"
        subprocess.run(["/usr/bin/swift", ROOT / "Scripts/Icon.swift", icons], check=True)
        subprocess.run(["/usr/bin/iconutil", "-c", "icns", icons, "-o", staging / ICON], check=True)
        sign = ["/usr/bin/codesign", "--force", "--sign", "-", "--timestamp=none"]
        subprocess.run([*sign, "--identifier", "org.winbridge.cli", staging / CLI], check=True)
        subprocess.run([*sign, staging], check=True)
        publish(staging, target)
    return target


def main():
    parser = argparse.ArgumentParser(description=__doc__, allow_abbrev=False)
    parser.add_argument(
        "--install", action="store_true", help="Установить в ~/Applications и ~/.local/bin"
    )
    parser.add_argument(
        "--scratch-path",
        type=Path,
        default=Path.home() / "Library/Caches/WinBridge/app-build",
        help="Отдельный рабочий каталог SwiftPM",
    )
    args = parser.parse_args()
    if platform.system() != "Darwin" or platform.machine() != "arm64":
        parser.error("Требуется macOS на Apple Silicon и терминал в режиме ARM64.")
    os.environ["DEVELOPER_DIR"] = "/Library/Developer/CommandLineTools"
    try:
        app = build(args.scratch_path.expanduser().resolve())
        print(f"Сборка готова — {app}")
        if args.install:
            location, cli = install(app, Path.home())
            print(f"Установлены {location} и {cli}")
    except (
        OSError,
        ValueError,
        plistlib.InvalidFileException,
        subprocess.CalledProcessError,
    ) as exc:
        parser.exit(1, f"{exc}\n")


if __name__ == "__main__":
    main()
