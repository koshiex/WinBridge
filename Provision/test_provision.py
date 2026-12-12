import base64
import json
import subprocess
import tempfile
import unittest
import xml.etree.ElementTree as ET
from pathlib import Path
from types import SimpleNamespace
from unittest import mock

import provision


class SafetyTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.folder = Path(tmp.name)
        self.disk = self.folder / "new disk.qcow2"
        self.disk.write_bytes(b"QFI\xfb" + (3).to_bytes(4, "big") + bytes(96))
        self.info = {"format": "qcow2", "virtual-size": 80 << 30}
        self.extent = {
            "start": 0,
            "length": 80 << 30,
            "depth": 0,
            "data": False,
            "zero": True,
            "present": False,
        }

    def probe(self, info, extents):
        with mock.patch.object(
            subprocess, "check_output", side_effect=[json.dumps(info), json.dumps(extents)]
        ):
            provision.check_disk(self.disk, "qemu-img")

    def test_blank_qcow2(self):
        self.probe(self.info, [self.extent])

    def test_reject_existing_data_backing_and_snapshots(self):
        for extra in [
            {"format": "raw"},
            {"backing-filename": "old"},
            {"snapshots": [{}]},
            {"virtual-size": 63 << 30},
        ]:
            with self.subTest(extra=extra), self.assertRaises(ValueError):
                self.probe(dict(self.info, **extra), [self.extent])
        for extra in [
            {"zero": False},
            {"data": True},
            {"depth": 1},
            {"start": 128},
            {"length": 12},
        ]:
            with self.subTest(extra=extra), self.assertRaises(ValueError):
                self.probe(self.info, [dict(self.extent, **extra)])
        with self.assertRaises(ValueError):
            self.probe(self.info, [])

    def test_reject_symlinks_and_external_metadata_before_running_qemu(self):
        other = self.folder / "link"
        other.symlink_to(self.disk)
        with mock.patch.object(subprocess, "check_output") as run:
            with self.assertRaises(ValueError):
                provision.check_disk(other, "qemu-img")
            for index in [0, 8, 79]:
                original = bytearray(self.disk.read_bytes())
                bad = original.copy()
                bad[index] ^= 4
                self.disk.write_bytes(bad)
                with self.assertRaises(ValueError):
                    provision.check_disk(self.disk, "qemu-img")
                self.disk.write_bytes(original)
            run.assert_not_called()

    def test_no_license_partition_activation_or_security_changes(self):
        for password in [None, "aB9moreThanSixteenWords"]:
            answer = provision.answer_file("wb-001.cmd", password)
            root = ET.fromstring(answer)
            for name in [
                "WillWipeDisk",
                "Format",
                "DiskConfiguration",
                "InstallTo",
                "ImageInstall",
                "AcceptEula",
                "HideEULAPage",
                "ProductKey",
                "AutoLogon",
                "Bypass",
                "LabConfig",
            ]:
                self.assertNotIn(name.lower(), answer.lower())
            pe = root.find(".//{*}settings[@pass='windowsPE']")
            self.assertEqual(pe.findtext(".//{*}OptIn"), "false")
            self.assertIn("wb-001.cmd", answer)
            self.assertIn("FirstLogonCommands", answer)
            self.assertIn("specialize", answer)
            self.assertTrue(
                all(
                    el.attrib["processorArchitecture"] == "arm64"
                    for el in root.findall(".//{*}component")
                )
            )
            value = root.findtext(".//{*}LocalAccount/{*}Password/{*}Value")
            if password is None:
                self.assertNotIn("LocalAccounts", answer)
                self.assertNotIn("HideOnlineAccountScreens", answer)
            else:
                self.assertNotIn(password, answer)
                self.assertEqual(base64.b64decode(value).decode("utf-16le"), password + "Password")

    def test_freshly_created_and_nonempty_qcow2(self):
        import shutil

        if not shutil.which("qemu-img") or not shutil.which("qemu-io"):
            self.skipTest("qemu-img and qemu-io are needed for this integration test")
        path = self.folder / "probe.qcow2"
        subprocess.run(["qemu-img", "create", "-q", "-f", "qcow2", path, "80G"], check=True)
        provision.check_disk(path, "qemu-img")
        subprocess.run(
            ["qemu-io", "-f", "qcow2", "-c", "write -P 0x42 0 4096", path],
            stdout=subprocess.DEVNULL,
            check=True,
        )
        with self.assertRaises(ValueError):
            provision.check_disk(path, "qemu-img")

    def test_installer_removes_read_only_media_attribute(self):
        script = Path(provision.__file__).with_name("setup.cmd").read_text(encoding="ascii")
        copy = next(line for line in script.splitlines() if line.startswith("robocopy.exe"))
        self.assertIn("/A-:R", copy.split())

    def test_privileged_stage_only_grants_access_to_invoking_user(self):
        script = Path(provision.__file__).with_name("setup.cmd").read_text(encoding="ascii")
        self.assertIn("WindowsIdentity]::GetCurrent().User.Value", script)
        self.assertIn("ArgumentList @('grant',$sid)", script)
        self.assertIn("GetFolderPath('Startup')", script)
        self.assertNotIn("Graphics", script)
        for term in [
            "executionpolicy",
            "disableRealtimeMonitoring",
            "disableantispyware",
            "new-netfirewallrule",
            "autoLogon",
            "powershell -enc",
        ]:
            self.assertNotIn(term.lower(), script.lower())

    def test_bad_media_is_rejected_before_mount(self):
        with mock.patch.object(subprocess, "run") as run, self.assertRaises(ValueError):
            provision.verify_digest(self.disk, "a" * 64)
        run.assert_not_called()

    def test_exclusive_output(self):
        path = self.folder / "existing.iso"
        path.write_bytes(b"keep")
        with self.assertRaises(FileExistsError):
            provision.publish(self.disk, path)
        self.assertEqual(path.read_bytes(), b"keep")

    def test_outputs_must_be_distinct_and_outside_guest_files(self):
        guest = self.folder / "publish"
        guest.mkdir()
        alias = self.folder / "publish-alias"
        alias.symlink_to(guest, target_is_directory=True)
        iso = self.folder / "test.iso"
        for output, password in [
            (iso, iso),
            (iso, guest / "test.password"),
            (alias / "test.iso", None),
        ]:
            options = SimpleNamespace(
                guest=guest,
                output=output,
                local_account=password,
                disk=self.disk,
                qemu_img="qemu-img",
            )
            with (
                self.subTest(output=output, password=password),
                mock.patch.object(provision, "check_disk"),
                mock.patch.object(provision, "copy_guest", side_effect=ValueError()) as copy,
            ):
                with self.assertRaises(ValueError):
                    provision.build(options)
                copy.assert_not_called()
        self.assertEqual(list(guest.iterdir()), [])
        self.assertFalse(iso.exists())

    def test_output_parents_cannot_use_alternate_case_on_apfs(self):
        guest = self.folder / "publish"
        nested = guest / "lib"
        nested.mkdir(parents=True)
        alias = self.folder / "PUBLISH"
        if not alias.exists():
            self.skipTest("case-sensitive volume")
        self.assertTrue(alias.samefile(guest))
        for path, password in [
            (alias / "lib" / "setup.iso", None),
            (self.folder / "setup.iso", alias / "setup.password"),
        ]:
            options = SimpleNamespace(
                guest=guest, output=path, local_account=password,
                disk=self.disk, qemu_img="qemu-img",
            )
            with self.subTest(path=path), mock.patch.object(
                provision, "check_disk", side_effect=AssertionError("did not reject alias")
            ):
                with self.assertRaisesRegex(ValueError, "outside"):
                    provision.build(options)

    def test_guest_requires_real_arm64_executable_and_no_symlinks(self):
        src = self.folder / "publish"
        src.mkdir()
        dst = self.folder / "out"
        guest = src / "WinBridge.Guest.exe"
        guest.write_bytes(b"not a windows binary")
        with self.assertRaises(ValueError):
            provision.copy_guest(src, dst)
        stub = bytearray(80)
        stub[:2] = b"MZ"
        stub[60:64] = (64).to_bytes(4, "little")
        stub[64:70] = b"PE\0\0\x64\xaa"
        guest.write_bytes(stub)
        link = src / "bad.dll"
        link.symlink_to(self.disk)
        with self.assertRaises(ValueError):
            provision.copy_guest(src, dst)
        link.unlink()
        provision.copy_guest(src, dst)
        self.assertEqual((dst / guest.name).read_bytes(), stub)


if __name__ == "__main__":
    unittest.main()
