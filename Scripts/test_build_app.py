"""Exercise the installer against an isolated home, without starting the app."""

import os
import shutil
import tempfile
import unittest
from pathlib import Path
from unittest import mock

import build_app


class CommandLineTests(unittest.TestCase):
    def test_uses_selected_developer_tools(self):
        selected = "/Applications/Xcode.app/Contents/Developer"
        with (
            mock.patch.dict(os.environ, DEVELOPER_DIR=selected),
            mock.patch("sys.argv", ["build_app.py"]),
            mock.patch("sys.stdout"),
            mock.patch.object(build_app, "build") as build,
        ):
            build.side_effect = lambda _: self.assertEqual(os.environ.get("DEVELOPER_DIR"), selected)
            build_app.main()
            build.assert_called_once()

    def test_abbreviations_do_not_install(self):
        with (
            mock.patch("sys.argv", ["build_app.py", "--inst"]),
            mock.patch("sys.stderr"),
            mock.patch.object(build_app, "build") as build,
            mock.patch.object(build_app, "install") as install,
        ):
            with self.assertRaises(SystemExit) as error:
                build_app.main()
            self.assertEqual(error.exception.code, 2)
            install.assert_not_called()
            build.assert_not_called()


class LocalInstallTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.source = build_app.ROOT / "dist" / "WinBridge.app"
        if not cls.source.is_dir():
            raise RuntimeError("Build the app first with python3 Scripts/build_app.py")

    def setUp(self):
        tmp = tempfile.TemporaryDirectory(prefix="WinBridge test ")
        self.addCleanup(tmp.cleanup)
        self.home = Path(tmp.name)
        self.app = self.home / "Applications" / "WinBridge.app"
        self.cli = self.home / ".local" / "bin" / "winbridge"

    def install(self):
        build_app.install(self.source, self.home)

    def test_install_then_update(self):
        self.install()
        previous = self.app.stat().st_ino
        self.assertTrue(self.cli.is_symlink())
        self.assertFalse(os.path.isabs(os.readlink(self.cli)))
        self.assertTrue(self.cli.samefile(self.app / "Contents/Helpers/winbridge"))
        self.install()
        self.assertNotEqual(self.app.stat().st_ino, previous)
        build_app.verify(self.app)

    def test_unrelated_cli_preserved(self):
        self.cli.parent.mkdir(parents=True)
        self.cli.write_bytes(b"mine")
        with self.assertRaises(ValueError):
            self.install()
        self.assertEqual(self.cli.read_bytes(), b"mine")
        self.assertFalse(self.app.exists())

    def test_unrelated_dangling_link_preserved(self):
        self.cli.parent.mkdir(parents=True)
        self.cli.symlink_to("elsewhere")
        with self.assertRaises(ValueError):
            self.install()
        self.assertEqual(os.readlink(self.cli), "elsewhere")
        self.assertFalse(self.app.exists())

    def test_unrelated_application_preserved(self):
        self.app.mkdir(parents=True)
        (self.app / "keep").write_bytes(b"mine")
        with self.assertRaises(ValueError):
            self.install()
        self.assertEqual((self.app / "keep").read_bytes(), b"mine")
        self.assertFalse(os.path.lexists(self.cli))

    def test_modified_application_preserved(self):
        self.install()
        addon = self.app / "private.txt"
        addon.write_bytes(b"mine")
        with self.assertRaises(ValueError):
            self.install()
        self.assertEqual(addon.read_bytes(), b"mine")
        self.assertTrue(self.cli.exists())

    def test_symlink_to_existing_app_preserved(self):
        other = self.home / "outside" / "WinBridge.app"
        shutil.copytree(self.source, other)
        self.app.parent.mkdir()
        self.app.symlink_to(other)
        with self.assertRaises(ValueError):
            self.install()
        self.assertTrue(self.app.is_symlink())
        self.assertFalse(os.path.lexists(self.cli))

    def test_modified_signed_resource_preserved(self):
        self.install()
        icon = self.app / build_app.ICON
        icon.write_bytes(b"modified")
        with self.assertRaises(ValueError):
            self.install()
        self.assertEqual(icon.read_bytes(), b"modified")

    def test_no_dangling_cli_on_publication_error(self):
        with (
            mock.patch.object(build_app, "publish", side_effect=OSError()),
            self.assertRaises(OSError),
        ):
            self.install()
        self.assertFalse(os.path.lexists(self.cli))
        self.assertFalse(self.app.exists())

    def test_foreign_directory_links_are_not_followed(self):
        outside = self.home / "different folder"
        outside.mkdir()
        self.app.parent.symlink_to(outside, target_is_directory=True)
        with self.assertRaises(ValueError):
            self.install()
        self.assertEqual(list(outside.iterdir()), [])
        self.assertFalse(os.path.lexists(self.cli))
