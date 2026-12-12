"""Host-independent checks for the runtime installer and QMP smoke test."""

import io
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import Mock, patch

from install import install
from smoke import QMP, capture, framebuffer


class RuntimeTests(unittest.TestCase):
    def setUp(self):
        work = tempfile.TemporaryDirectory()
        self.addCleanup(work.cleanup)
        self.root = Path(work.name)

    def test_qmp_ignores_async_resume(self):
        channel = Mock()
        channel.readline = io.BytesIO(
            b'{"QMP":{}}\n{"return":{}}\n{"event":"RESUME"}\n{"return":{"running":true}}\n'
        ).readline
        client = QMP(channel)
        self.assertTrue(client.call('query-status')['running'])
        self.assertEqual(json.loads(channel.write.call_args.args[0])['execute'], 'query-status')

    def test_qmp_error_reaches_test_result(self):
        channel = Mock()
        channel.readline = io.BytesIO(
            b'{"QMP":{}}\n{"return":{}}\n{"error":{"desc":"No display"}}\n'
        ).readline
        with self.assertRaisesRegex(RuntimeError, 'screendump.*No display'):
            QMP(channel).call('screendump')

    def test_no_success_for_placeholder_or_black_frame(self):
        (self.root / 'serial.log').write_bytes(b'UEFI Interactive Shell')
        placeholder = (2, 1, b'\0\0\0\xff\xff\xff')
        black = (2, 1, bytes(6))
        with patch('smoke.framebuffer', side_effect=[placeholder, black]), \
                patch('smoke.time.monotonic', side_effect=[0, 1, 2, 30]), \
                patch('smoke.time.sleep'):
            with self.assertRaisesRegex(RuntimeError, 'live framebuffer'):
                capture(Mock(), self.root, placeholder)

    def test_uefi_requires_both_the_serial_message_and_a_changed_frame(self):
        serial = self.root / 'serial.log'
        serial.touch()
        ppm = self.root / 'uefi.ppm'
        ppm.write_bytes(b'P6\n2 1\n255\n\x00\xff\xff\xff\x00\x00')
        with patch('smoke.time.sleep', side_effect=lambda _: serial.write_bytes(b'UEFI Interactive Shell')) as wait:
            self.assertEqual(capture(Mock(), self.root, (2, 1, bytes(6))), [2, 1])
        wait.assert_called_once()

    def test_reject_incomplete_screenshot(self):
        ppm = self.root / 'short.ppm'
        ppm.write_bytes(b'P6\n8 4\n255\n\x01')
        with self.assertRaisesRegex(RuntimeError, 'truncated'):
            framebuffer(Mock(), ppm)

    def test_installer_refuses_existing_destination_and_dangling_symlink(self):
        destination = self.root / 'runtime'
        destination.mkdir()
        symlink = self.root / 'alias'
        symlink.symlink_to(self.root / 'missing')
        for path in [destination, symlink]:
            with self.subTest(path=path), self.assertRaises(FileExistsError):
                install(self.root, path)

    def test_failed_smoke_leaves_no_selected_runtime(self):
        destination = self.root / 'runtime'
        with patch('install.install_binaries'), patch('install.firmware'), patch('install.notices'), \
                patch('install.subprocess.run', side_effect=RuntimeError('probe failed')):
            with self.assertRaisesRegex(RuntimeError, 'probe failed'):
                install(self.root, destination)
        self.assertEqual(list(self.root.iterdir()), [])


if __name__ == '__main__':
    unittest.main()
