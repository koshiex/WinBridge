"""Exercise the CLI without a VM. Requires permission to bind private Unix sockets."""

import hashlib
import json
import os
import select
import socket
import subprocess
import sys
import tempfile
import time
import unittest
import uuid
from contextlib import contextmanager
from pathlib import Path


CLI = Path(sys.argv.pop(1)).resolve() if len(sys.argv) > 1 else Path(".build/debug/winbridge")
READY = {"interactive": True, "session": 1, "architecture": "Arm64", "version": 1}


class CLITests(unittest.TestCase):
    def setUp(self):
        # FileManager resolves the home directory on macOS through Core Foundation.
        folder = tempfile.TemporaryDirectory(dir="/tmp")
        self.addCleanup(folder.cleanup)
        self.home = Path(folder.name)
        self.name = uuid.uuid4().hex
        machine = self.home / "Library/Application Support/WinBridge/VMs" / self.name
        machine.mkdir(mode=0o700, parents=True)
        config = dict(name=self.name, cpus=4, memoryMiB=8192, diskGiB=64, graphics="basic", network=False)
        (machine / "machine.json").write_text(json.dumps(config), encoding="utf-8")
        digest = hashlib.sha256(str(machine).encode()).hexdigest()[:24]
        self.run_dir = Path(f"/private/tmp/wb-{os.getuid()}-{digest}")
        self.run_dir.mkdir(mode=0o700)
        self.addCleanup(self.cleanup_run_directory)

    def cleanup_run_directory(self):
        for child in self.run_dir.iterdir():
            child.unlink()
        self.run_dir.rmdir()

    def command(self, action, *args):
        env = dict(os.environ, CFFIXED_USER_HOME=str(self.home))
        process = subprocess.Popen(
            [CLI, action, self.name, *args], stdout=subprocess.PIPE, stderr=subprocess.PIPE,
            env=env, umask=0o022, text=True,
        )
        self.addCleanup(self.reap, process)
        return process

    @staticmethod
    def reap(process):
        if process.poll() is None:
            process.kill()
        process.communicate()

    def result(self, process, code=0):
        stdout, stderr = process.communicate(timeout=5)
        self.assertEqual(process.returncode, code, stdout + stderr)
        reply = json.loads(stdout)
        self.assertEqual(reply["ok"], code == 0)
        return reply["result" if code == 0 else "error"]

    @contextmanager
    def listener(self, name):
        with socket.socket(socket.AF_UNIX) as server:
            server.bind(str(self.run_dir / name))
            server.listen(1)
            server.settimeout(4)
            yield server

    @contextmanager
    def client(self, server, process):
        deadline = time.monotonic() + 4
        while not select.select([server], [], [], 0.05)[0]:
            self.assertLess(time.monotonic(), deadline, "No CLI connection within 4 s")
            if process.poll() is not None:
                self.fail(str(process.communicate()))
        with server.accept()[0] as conn:
            conn.settimeout(4)
            with conn.makefile("rwb", buffering=0) as stream:
                yield stream

    @staticmethod
    def reply(stream, response):
        stream.write(json.dumps(response).encode() + b"\n")

    def test_wait_retries_only_ping_until_interactive(self):
        with self.listener("guest.sock") as server:
            process = self.command("wait")
            for result in (None, dict(READY, interactive=False), dict(READY, session=0), READY):
                with self.client(server, process) as stream:
                    request = json.loads(stream.readline())
                    self.assertEqual((request["op"], request["args"]), ("ping", {}))
                    if result is not None:
                        self.reply(stream, {"id": request["id"], "ok": True, "result": result})
            self.assertEqual(self.result(process), READY)

    def test_wait_stops_at_deadline_even_when_connected(self):
        with self.listener("guest.sock") as server:
            start = time.monotonic()
            process = self.command("wait", "1")
            with self.client(server, process) as stream:
                self.assertEqual(json.loads(stream.readline())["op"], "ping")
                self.assertEqual(self.result(process, 1)["code"], "timeout")
            self.assertLess(time.monotonic() - start, 2)

    def test_wait_rejects_numeric_interactive(self):
        with self.listener("guest.sock") as server:
            process = self.command("wait", "1")
            with self.client(server, process) as stream:
                request = json.loads(stream.readline())
                self.reply(stream, {"id": request["id"], "ok": True, "result": dict(READY, interactive=1)})
            self.assertEqual(self.result(process, 1)["code"], "invalid_reply")

    def test_stop_asks_interactive_windows_to_shutdown_without_force(self):
        with self.listener("guest.sock") as server:
            process = self.command("stop")
            with self.client(server, process) as stream:
                request = json.loads(stream.readline())
                self.assertEqual(request["op"], "ping")
                self.reply(stream, {"id": request["id"], "ok": True, "result": READY})
                request = json.loads(stream.readline())
                self.assertEqual(request["op"], "run")
                self.assertEqual(request["args"], {
                    "path": r"C:\Windows\System32\shutdown.exe", "arguments": ["/s", "/t", "0"],
                })
                self.reply(stream, {"id": request["id"], "ok": True, "result": {"pid": 132}})
            self.assertEqual(self.result(process), {"requested": "shutdown"})

    def test_stop_without_agent_uses_acpi(self):
        with self.listener("control.sock") as server:
            process = self.command("stop")
            with self.client(server, process) as stream:
                self.reply(stream, {"QMP": {}})
                for operation in ("qmp_capabilities", "system_powerdown"):
                    request = json.loads(stream.readline())
                    self.assertEqual(request["execute"], operation)
                    self.reply(stream, {"id": request["id"], "return": {}})
            self.assertEqual(self.result(process), {"requested": "shutdown"})

    def test_studio_resolves_path_then_launches_once(self):
        directory = r"C:\Users\Test\AppData\Local\Programs\Robin Platform\2.0.0\Studio"
        with self.listener("guest.sock") as server:
            process = self.command("studio")
            with self.client(server, process) as stream:
                request = json.loads(stream.readline())
                self.assertEqual(request["op"], "powershell")
                self.assertNotIn("Start-Process", request["args"]["script"])
                result = {"exitCode": 0, "stdout": directory + "\r\n", "stderr": ""}
                self.reply(stream, {"id": request["id"], "ok": True, "result": result})
            with self.client(server, process) as stream:
                request = json.loads(stream.readline())
                self.assertEqual(request["op"], "run")
                self.assertEqual(request["args"], {
                    "path": directory + r"\Studio.exe", "arguments": [], "workingDirectory": directory,
                })
                self.reply(stream, {"id": request["id"], "ok": True, "result": {"pid": 99}})
            self.assertEqual(self.result(process), {"pid": 99})

    def test_invalid_arguments(self):
        for args in [("wait", "0"), ("wait", "-1"), ("wait", "1.5"), ("move", "0"), ("studio", "x")]:
            self.assertEqual(self.result(self.command(*args), 2)["code"], "usage")

    def display_command(self, server, action, *args, code=0):
        process = self.command(action, *args)
        with self.client(server, process) as stream:
            self.reply(stream, {"QMP": {}})
            for operation in ("qmp_capabilities", "screendump"):
                request = json.loads(stream.readline())
                self.assertEqual(request["execute"], operation)
                if operation == "screendump":
                    image = Path(request["arguments"]["filename"])
                    self.assertEqual(image.parent, self.run_dir)
                    image.write_bytes(b"P6\n2 2\n255\n" + bytes(12))
                self.reply(stream, {"id": request["id"], "return": {}})
            if action == "move":
                request = json.loads(stream.readline())
                self.assertEqual(request["execute"], "input-send-event")
                self.assertEqual(request["arguments"]["events"], [
                    {"type": "abs", "data": {"axis": "x", "value": 32767}},
                    {"type": "abs", "data": {"axis": "y", "value": 0}},
                ])
                self.reply(stream, {"id": request["id"], "return": {}})
            self.assertEqual(stream.readline(), b"")
        return self.result(process, code)

    def test_move_never_presses_button(self):
        with self.listener("control.sock") as server:
            self.display_command(server, "move", "1", "0")

    def test_screenshots_are_private_and_never_replace_files(self):
        with self.listener("control.sock") as server:
            output = self.home / "screen.png"
            self.display_command(server, "screen", output)
            self.assertTrue(output.read_bytes().startswith(b"\x89PNG\r\n\x1a\n"))
            self.assertEqual(output.stat().st_mode & 0o777, 0o600)
            output.write_bytes(b"preserve")
            self.display_command(server, "screen", output, code=1)
            self.assertEqual(output.read_bytes(), b"preserve")
            self.assertFalse(list(self.home.glob(".winbridge-*")))


if __name__ == "__main__":
    unittest.main()
