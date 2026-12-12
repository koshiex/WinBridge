"""Check real QMP pixels and input against a temporary Windows form on an idle VM."""

import json
import secrets
import struct
import subprocess
import tempfile
import time
from contextlib import suppress
from pathlib import Path

from bridge import Bridge, arguments, script


def pixel(path: Path, x: int, y: int) -> tuple[int, int, int]:
    # sips is part of macOS. Avoid an image library dependency in the test harness.
    bmp = path.with_suffix(".bmp")
    subprocess.run(["/usr/bin/sips", "-s", "format", "bmp", path, "--out", bmp],
                   stdout=subprocess.DEVNULL, check=True)
    data = bmp.read_bytes()
    offset = struct.unpack_from("<I", data, 10)[0]
    width, height, _, bpp = struct.unpack_from("<iiHH", data, 18)
    if data[:2] != b"BM" or bpp not in (24, 32) or not (0 <= x < width and 0 <= y < abs(height)):
        raise RuntimeError("Unexpected screen dimensions or bitmap format")
    line = abs(height) - 1 - y if height > 0 else y
    pos = offset + line * ((width * bpp + 31) // 32 * 4) + x * (bpp // 8)
    blue, green, red = struct.unpack_from("BBB", data, pos)
    return red, green, blue


def main():
    options = arguments(__doc__)
    host = Bridge(options)
    token = "WB" + secrets.token_hex(10)
    shell = host.powershell("Join-Path $PSHOME 'powershell.exe'")
    ps = script("console.ps1").replace("WINBRIDGE_TEST_ID", token)
    pid = host.rpc("run", path=shell, arguments=[
        "-NoLogo", "-NoProfile", "-NonInteractive", "-STA", "-WindowStyle", "Hidden", "-Command", ps,
    ])["pid"]

    def wait(state):
        element = host.rpc("ui.wait", name=f"{token} {state}", timeoutMs=12000)["element"]
        if element["processId"] != pid or element["offscreen"]:
            raise RuntimeError("Expected the active WinBridge console probe")
        return element

    def console(command, *args):
        reply = subprocess.run([options.cli, command, options.vm, *map(str, args)],
                               timeout=25, capture_output=True, check=True)
        return json.loads(reply.stdout)["result"]

    try:
        rect = wait("surface")["bounds"]
        x = round(rect["x"] + rect["width"] / 2)
        y = round(rect["y"] + rect["height"] / 2)
        with tempfile.TemporaryDirectory() as folder:
            def verify(color):
                for i in range(8):
                    time.sleep(0.15)
                    dest = Path(folder) / f"{color}-{i}.png"
                    info = console("screen", dest)
                    if dest.stat().st_mode & 0o777 != 0o600:
                        raise RuntimeError("Public screenshot file")
                    # Windows may composite the mouse pointer at the click position.
                    rgb = pixel(dest, round(rect["x"] + rect["width"] * 0.25), y)
                    if rgb[color] > 180 and max(v for j, v in enumerate(rgb) if j != color) < 75:
                        return [info["width"], info["height"]]
                raise RuntimeError(f"Expected channel {color} in the QEMU scanout, received {rgb}")

            console("move", 0, 0)
            verify(0)
            console("move", x, y)
            wait("hover")
            console("click", x, y)
            wait("clicked")
            verify(1)
            console("key", "f8")
            wait("key")
            size = verify(2)
            print(json.dumps({"ok": True, "qmpPixels": size, "colors": ["red", "green", "blue"],
                              "hover": True, "click": True, "key": True}))
    finally:
        with suppress(RuntimeError):
            host.rpc("ui.invoke", name=f"{token} close")


if __name__ == "__main__":
    main()
