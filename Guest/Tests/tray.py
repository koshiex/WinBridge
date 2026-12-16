"""Check the visible Windows 11 system tray on an idle, unlocked desktop."""

import json
import subprocess
import tempfile
from pathlib import Path

from bridge import Bridge, Pixels, arguments, script


def missing(ink: int, reference: int) -> bool:
    # The clock may change by a digit between captures. A clipped glyph
    # loses considerably more of its foreground than a normal clock tick.
    return ink < 4 or ink < 0.8 * reference


def foreground(pixels: Pixels, region: dict) -> int:
    def luma(x, y):
        r, g, b = pixels.rgb(x, y)
        return (r + 2 * g + b) // 4

    left, top = region["x"], region["y"]
    background = luma(left, top)
    return sum(abs(luma(x, y) - background) >= 48
               for y in range(top, top + region["height"])
               for x in range(left, left + region["width"]))


def main():
    options = arguments(__doc__)
    host = Bridge(options)
    samples = json.loads(host.powershell(script("tray.ps1"), 60_000))
    if not samples:
        raise RuntimeError("No visible SystemTrayIcon controls. Check the desktop and taskbar.")
    with tempfile.TemporaryDirectory() as folder:
        path = Path(folder) / "frame.png"
        subprocess.run([options.cli, "screen", options.vm, path], check=True,
                       capture_output=True, timeout=25)
        pixels = Pixels(path)
    blank = []
    for sample in samples:
        isolated = sample["reference"]
        guest = sample["ink"]
        screen = foreground(pixels, sample)
        print(sample["button"], "guest", guest, "QMP", screen, "isolated", isolated)
        if missing(guest, isolated) or missing(screen, isolated):
            blank.append(sample["button"])
    if blank:
        raise RuntimeError(f"Empty or clipped system tray buttons: {', '.join(blank)}")


if __name__ == "__main__":
    main()
