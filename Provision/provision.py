#!/usr/bin/env python3
"""Create a private companion CD for a new Windows 11 ARM64 machine."""

import argparse
import base64
import hashlib
import json
import os
import secrets
import shutil
import string
import subprocess
import tempfile
from contextlib import contextmanager
from pathlib import Path
from xml.etree import ElementTree as ET

# Pinned, independently distributed driver archive. Windows verifies the CAT signatures.
RELEASE = "https://github.com/utmapp/viogpu-wddm/releases/download/v0.6/"
TOOLS = (
    "utm-guest-tools-0.1.276.iso",
    "3acf5b779f8bffd2e6e783bb6c7a33eca359b9eb264c8480412192d2184c817f",
)
AGENT = "WinBridge.Guest.exe"


def check_disk(path, qemu_img):
    """Reject backing chains, external data, snapshots or existing guest data."""
    if path.is_symlink() or not path.is_file():
        raise ValueError("A new regular qcow2 is required")
    with path.open("rb") as stream:
        header = stream.read(104)
    if (
        len(header) != 104
        or header[:8] != b"QFI\xfb\x00\x00\x00\x03"
        or any(header[8:20])
        or any(header[60:72])
        or any(header[72:80])
    ):
        raise ValueError(
            "Expected a standalone qcow2 v3 without snapshots or incompatible features"
        )

    def probe(command):
        return json.loads(
            subprocess.check_output(
                [qemu_img, command, "-f", "qcow2", "--output=json", str(path.absolute())]
            )
        )

    info = probe("info")
    size = info.get("virtual-size", 0)
    if (
        info.get("format") != "qcow2"
        or size < (64 << 30)
        or info.get("snapshots")
        or info.get("backing-filename")
    ):
        raise ValueError("Use a new, standalone qcow2 of 64 GiB or larger")
    offset = 0
    for extent in probe("map"):
        length = extent.get("length", 0)
        if (
            extent.get("start") != offset
            or length <= 0
            or extent.get("depth") != 0
            or extent.get("data") is not False
            or extent.get("zero") is not True
            or extent.get("present") is True
        ):
            raise ValueError("Disk contains allocated or nonzero guest data")
        offset += length
    if offset != size:
        raise ValueError("Incomplete qcow2 allocation map")


def answer_file(script, password=None):
    """Do not answer the license, key or disk-selection prompts."""
    root = ET.Element(
        "unattend",
        {
            "xmlns": "urn:schemas-microsoft-com:unattend",
            "xmlns:wcm": "http://schemas.microsoft.com/WMIConfig/2002/State",
        },
    )

    def component(phase, name):
        section = ET.SubElement(root, "settings", {"pass": phase})
        return ET.SubElement(
            section,
            "component",
            name="Microsoft-Windows-" + name,
            processorArchitecture="arm64",
            publicKeyToken="31bf3856ad364e35",
            language="neutral",
            versionScope="nonSxS",
        )

    def command(group, stage, tag):
        cmd = ET.SubElement(
            group,
            "SynchronousCommand" if tag == "CommandLine" else "RunSynchronousCommand",
            {"wcm:action": "add"},
        )
        ET.SubElement(cmd, "Order").text = "1"
        # A random file name binds both passes to this guest's own read-only CD.
        ET.SubElement(cmd, tag).text = (
            rf"cmd.exe /d /c for %d in (D E F G H I J K L M N O P Q R S T U V W X Y Z) "
            rf"do @if exist %d:\{script} call %d:\{script} {stage}"
        )

    # Setup only caches an implicit answer file with a valid item in the current pass.
    setup = component("windowsPE", "Setup")
    ET.SubElement(ET.SubElement(setup, "Diagnostics"), "OptIn").text = "false"
    specialize = component("specialize", "Deployment")
    command(ET.SubElement(specialize, "RunSynchronous"), "drivers", "Path")
    shell = component("oobeSystem", "Shell-Setup")
    if password:
        oobe = ET.SubElement(shell, "OOBE")
        ET.SubElement(oobe, "HideOnlineAccountScreens").text = "true"
        ET.SubElement(oobe, "HideWirelessSetupInOOBE").text = "true"
        users = ET.SubElement(ET.SubElement(shell, "UserAccounts"), "LocalAccounts")
        account = ET.SubElement(users, "LocalAccount", {"wcm:action": "add"})
        ET.SubElement(account, "Name").text = "WinBridge"
        ET.SubElement(account, "Group").text = "Administrators"
        credential = ET.SubElement(account, "Password")
        # Windows SIM encoding is reversible. Treat the entire ISO as a secret.
        encoded = base64.b64encode((password + "Password").encode("utf-16le"))
        ET.SubElement(credential, "Value").text = encoded.decode("ascii")
        ET.SubElement(credential, "PlainText").text = "false"
    command(ET.SubElement(shell, "FirstLogonCommands"), "agent", "CommandLine")
    return ET.tostring(root, encoding="unicode", xml_declaration=True)


def verify_digest(path, expected):
    h = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            h.update(chunk)
    if h.hexdigest() != expected:
        raise ValueError(f"SHA-256 mismatch for {path.name}")


def publish(source, dest):
    """Atomic publication on the same volume, never clobbering an existing file."""
    os.chmod(source, 0o600)
    os.link(source, dest)


def arm64(path):
    with path.open("rb") as f:
        header = f.read(64)
        if len(header) != 64 or header[:2] != b"MZ":
            raise ValueError(f"{path.name} is not a Windows executable")
        f.seek(int.from_bytes(header[60:64], "little"))
        if f.read(6) != b"PE\0\0\x64\xaa":
            raise ValueError(f"{path.name} is not an ARM64 executable")


def copy_guest(src, dst):
    if src.is_symlink() or not src.is_dir():
        raise ValueError("Guest must be a trusted ARM64 publish directory")
    for item in src.rglob("*"):
        if item.is_symlink() or not (item.is_file() or item.is_dir()):
            raise ValueError("Unsafe file in Guest publish directory")
    arm64(src / AGENT)
    shutil.copytree(src, dst)


@contextmanager
def mounted(iso, mount):
    mount.mkdir()
    subprocess.run(
        [
            "hdiutil",
            "attach",
            "-readonly",
            "-nobrowse",
            "-noautoopen",
            "-mountpoint",
            str(mount),
            str(iso.absolute()),
        ],
        check=True,
    )
    try:
        yield mount
    finally:
        subprocess.run(["hdiutil", "detach", str(mount)], check=True)


def package(path, inf, driver):
    if not (path / inf).is_file() or not list(path.glob("*.cat")):
        raise ValueError(f"Incomplete signed driver {inf}")
    arm64(path / driver)


def copy_drivers(iso, stage):
    verify_digest(iso, TOOLS[1])
    with mounted(iso, stage.parent / "mounted") as disk:
        for name, inf, sysfile in [
            ("NetKVM", "netkvm.inf", "netkvm.sys"),
            ("vioserial", "vioser.inf", "vioser.sys"),
        ]:
            src = disk / "Drivers" / name / "w11" / "ARM64"
            package(src, inf, sysfile)
            shutil.copytree(src, stage / "$WinPEDriver$" / name)
        # Experimental GPU files must never be under the auto-install directory.
        gpu = disk / "Drivers" / "viogpu3d" / "w11" / "ARM64"
        package(gpu, "viogpu3d.inf", "viogpu3d.sys")
        shutil.copytree(gpu, stage / "Graphics")
        shutil.copyfile(disk / "virtio-win_license.txt", stage / "virtio-win_license.txt")


def new_password():
    alphabet = string.ascii_letters + string.digits
    while True:
        value = "".join(secrets.choice(alphabet) for _ in range(24))
        if (
            any(c.isdigit() for c in value)
            and any(c.isupper() for c in value)
            and any(c.islower() for c in value)
        ):
            return value


def build(args):
    output = args.output.absolute()
    if output.suffix.lower() != ".iso" or os.path.lexists(output):
        raise ValueError("Choose a new output file ending in .iso")
    if args.local_account and (
        os.path.lexists(args.local_account)
        or str(args.local_account.resolve()).casefold() == str(output.resolve()).casefold()
    ):
        raise ValueError("Choose a separate new path for the private guest password")
    for path in (output, args.local_account):
        # APFS commonly treats different spellings of the same component
        # as identical. Path.is_relative_to alone can miss those aliases.
        if path and any(
            folder.exists() and folder.samefile(args.guest)
            for folder in path.resolve().parents
        ):
            raise ValueError("Keep both ISO and password outside the guest publish directory")
    check_disk(args.disk, args.qemu_img)
    with tempfile.TemporaryDirectory(prefix=".winbridge-", dir=output.parent) as tmp:
        work = Path(tmp)
        stage = work / "stage"
        stage.mkdir()
        copy_guest(args.guest, stage / "Guest")
        copy_drivers(args.drivers_iso, stage)
        pwd = new_password() if args.local_account else None
        script = "wb-" + secrets.token_hex(12) + ".cmd"
        source = Path(__file__).with_name("setup.cmd")
        (stage / script).write_bytes(
            source.read_text(encoding="ascii").replace("\n", "\r\n").encode("ascii")
        )
        (stage / "Autounattend.xml").write_bytes(answer_file(script, pwd).encode("utf-8"))
        image = work / "tools.iso"
        subprocess.run(
            [
                "mkisofs",
                "-quiet",
                "-iso-level",
                "3",
                "-J",
                "-joliet-long",
                "-R",
                "-udf",
                "-V",
                "WINBRIDGE",
                "-o",
                str(image),
                str(stage),
            ],
            check=True,
        )
        check_disk(args.disk, args.qemu_img)
        if pwd:
            fd = os.open(args.local_account, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
            with os.fdopen(fd, "w", encoding="ascii") as f:
                f.write(pwd + "\n")
        publish(image, output)


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--disk", required=True, type=Path, help="new, standalone, powered-off qcow2")
    p.add_argument("--qemu-img", default="qemu-img", help="qemu-img executable")
    p.add_argument("--guest", required=True, type=Path, help="trusted win-arm64 publish directory")
    p.add_argument("--drivers-iso", required=True, type=Path, help=RELEASE + TOOLS[0])
    p.add_argument("--output", required=True, type=Path, help="new private companion ISO")
    p.add_argument(
        "--local-account",
        type=Path,
        metavar="NEW_PASSWORD_FILE",
        help="opt in to a local WinBridge account. The private ISO also contains the password.",
    )
    args = p.parse_args()
    os.umask(0o077)
    try:
        build(args)
    except (OSError, ValueError, subprocess.CalledProcessError) as exc:
        p.exit(1, f"Could not create WinBridge media. {exc}\n")
    print(args.output)


if __name__ == "__main__":
    main()
