"""Verify the local CLI against a disposable interactive Windows 11 VM."""

import base64
import json
import secrets
import struct
import time
from contextlib import suppress
from pathlib import PureWindowsPath

from bridge import Bridge, arguments, script


def check(condition: bool, message: str):
    if not condition:
        raise RuntimeError(message)


def check_files(host: Bridge, token: str, temp: str):
    name = f"WinBridge-{token}.bin"
    path = str(PureWindowsPath(temp) / name)
    data = secrets.token_bytes(71_123)
    try:
        for offset in range(0, len(data), 32_768):
            chunk = data[offset:offset + 32_768]
            reply = host.rpc("file.write", path=path, offset=offset, data=base64.b64encode(chunk).decode())
            check(reply["written"] == len(chunk), "Short file write")
        received = bytearray()
        while True:
            reply = host.rpc("file.read", path=path, offset=len(received), count=24_576)
            chunk = base64.b64decode(reply["data"], validate=True)
            received.extend(chunk)
            check(len(received) <= len(data), "Excess data in file")
            if reply["eof"]:
                break
            check(bool(chunk), "Empty intermediate read")
        check(received == data, "File content mismatch")
    finally:
        # The generated ASCII name is never derived from guest-controlled text.
        host.powershell(f"[IO.File]::Delete([IO.Path]::Combine([IO.Path]::GetTempPath(), '{name}'))")


def check_window(host: Bridge, token: str, powershell: str) -> dict:
    probe = script("probe.ps1").replace("WINBRIDGE_TEST_ID", token)
    guest_pid = host.rpc("run", path=powershell, arguments=[
        "-NoLogo", "-NoProfile", "-NonInteractive", "-STA", "-WindowStyle", "Hidden", "-Command", probe
    ])["pid"]

    def wait(label: str):
        element = host.rpc("ui.wait", name=f"{token} {label}", timeoutMs=20_000)["element"]
        check(element["processId"] == guest_pid, "Unexpected probe owner")
        return element

    try:
        wait("ready")
        tree = host.rpc("ui.tree", depth=1, limit=256)
        check(any(node["element"]["name"] == f"{token} window" for node in tree["nodes"]),
              "Probe missing from UI tree")
        shot = host.rpc("screenshot")
        png = base64.b64decode(shot["data"], validate=True)
        check(png.startswith(b"\x89PNG\r\n\x1a\n"), "Screenshot lacks PNG signature")
        shape = struct.unpack_from(">II", png, 16)
        check(shape == (shot["width"], shot["height"]), "PNG dimensions differ from response")

        editor = wait("editor")
        bounds = editor["bounds"]
        check(editor["enabled"] and not editor["offscreen"] and bounds is not None, "Editor not visible")
        x = int(bounds["x"] + bounds["width"] / 2)
        y = int(bounds["y"] + bounds["height"] / 2)
        start = time.perf_counter()
        host.rpc("click", x=x, y=y)
        wait("clicked")
        click_ms = 1000 * (time.perf_counter() - start)
        host.rpc("type", text="Проверка")
        wait("typed")
        host.rpc("ui.set", name=f"{token} editor", value="UI Automation")
        wait("set")
        host.rpc("ui.invoke", name=f"{token} invoke")
        wait("invoked")
        return {
            "screenshotPixels": list(shape),
            "clickToUIAObservationMs": round(click_ms, 2),
            "uiTree": True,
            "unicodeInput": True,
            "uiSetAndInvoke": True,
        }
    finally:
        # The probe also closes itself after two minutes if the channel fails.
        with suppress(RuntimeError):
            host.rpc("ui.invoke", name=f"{token} close")


def main():
    host = Bridge(arguments(__doc__))
    token = "WB" + secrets.token_hex(8)
    ping = host.rpc("ping")
    check(ping["interactive"] and ping["session"] > 0, "Interactive Windows session required")
    check(ping["architecture"].lower() == "arm64", "Expected ARM64 guest agent")
    info = json.loads(host.powershell(
        "[pscustomobject]@{status='Проверка'; temp=[IO.Path]::GetTempPath(); "
        "shell=(Join-Path $PSHOME 'powershell.exe')} | ConvertTo-Json -Compress"
    ))
    check(info["status"] == "Проверка", "PowerShell UTF-8 roundtrip failed")
    check_files(host, token, info["temp"])
    checks = check_window(host, token, info["shell"])
    print(json.dumps({"ok": True, "agent": ping, "files": True, "powershell": True, **checks}))


if __name__ == "__main__":
    main()
