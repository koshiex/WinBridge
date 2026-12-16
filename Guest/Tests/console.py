"""Check real QMP pixels and input against a temporary Windows form on an idle VM."""

import json
import secrets
import subprocess
import tempfile
import time
from contextlib import suppress
from pathlib import Path

from bridge import Bridge, Pixels, arguments, script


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
                    rgb = Pixels(dest).rgb(round(rect["x"] + rect["width"] * 0.25), y)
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
