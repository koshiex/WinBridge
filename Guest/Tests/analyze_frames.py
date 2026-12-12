"""Read WinBridge marker events or an existing recording cropped to the VM's display."""

import argparse
import json
import math
import re
import subprocess
from collections import defaultdict
from pathlib import Path

from motion import distribution


SOURCES = {
    "cocoa-draw": "QEMU Core Graphics redraws, before presentation",
    "metal-present": "QEMU Metal drawable presentations with positive presentedTime",
    "video": "frames sampled by a pre-existing recording, limited by its capture cadence",
}


def decode(row: bytes) -> int | None:
    """Find MotionProbe's guarded 16-bit code on an RGB24 row at guest pixel scale."""
    for offset in range(0, len(row) - 310 * 3, 3):
        if row[offset] < 190 or row[offset + 1] > 85 or not 85 <= row[offset + 2] <= 210:
            continue
        end = offset + 310 * 3
        if row[end] < 190 or row[end + 1] < 150 or row[end + 2] > 85:
            continue
        code = 0
        for i in range(16):
            start = offset + (22 + i * 18) * 3
            red, green, blue = row[start:start + 3]
            if min(red, green, blue) > 185:
                code |= 1 << i
            elif red > 75 or not (75 <= green <= 190 and 75 <= blue <= 190):
                break
        else:
            return code
    return None


def analyze(source: str, frames: list[tuple[float, int]]) -> list[dict]:
    """Deduplicate repeated frames. Never infer missing events from the monitor refresh rate."""
    runs = []
    active = []

    def finish():
        if not active:
            return
        changes = [active[0]]
        for sample in active[1:]:
            if sample[1] != changes[-1][1]:
                changes.append(sample)
        duration = changes[-1][0] - changes[0][0]
        periods = [1000 * (b[0] - a[0]) for a, b in zip(changes, changes[1:])]
        runs.append({
            "source": source,
            "scope": SOURCES[source],
            "firstCode": changes[0][1],
            "lastCode": changes[-1][1],
            "sampleSpanSeconds": round(active[-1][0] - active[0][0], 6),
            "transitionSpanSeconds": round(duration, 6),
            "distinctFrames": len(changes),
            "repeatedSamples": len(active) - len(changes),
            "unobservedCodes": changes[-1][1] - changes[0][1] + 1 - len(changes),
            "distinctFramesPerSecond": round(len(periods) / duration, 3) if duration > 0 else None,
            "transitionMs": distribution(periods) if periods else None,
        })
        active.clear()

    # Metal callbacks may arrive out of order. At equal presentation times count only one image.
    for time, code in sorted(dict(frames).items()):
        if not math.isfinite(time) or time < 0 or not 0 <= code <= 65535:
            raise ValueError("Invalid timestamp or frame code")
        if active and code < active[-1][1]:
            finish()
        if code > 12:  # the first twelve moves are warm-up in MotionProbe.cs
            active.append((time, code))
    finish()
    return runs


def read_log(path: Path) -> dict:
    sources = defaultdict(list)
    modes = set()
    with path.open("r", encoding="utf-8", errors="replace") as log:
        for line in log:
            if not line.startswith("WBFRAMEv1 "):
                continue
            fields = line.split()
            if len(fields) == 3 and fields[1] == "mode":
                modes.add(fields[2])
            elif len(fields) == 4 and fields[1] in ("cocoa-draw", "metal-present"):
                kind, when, marker = fields[1:]
                sources[kind].append((float(when), int(marker)))
    return {"modes": sorted(modes), "runs": [run for s in sources for run in analyze(s, sources[s])]}


def read_video(path: Path, size: str | None, crop: str | None) -> dict:
    # Only read a local file, never use a screen capture input or a network protocol.
    if not path.is_file():
        raise ValueError("Provide an existing cropped local recording")
    source = str(path.resolve())
    metadata = subprocess.check_output([
        "ffprobe", "-v", "error", "-protocol_whitelist", "file",
        "-select_streams", "v:0", "-show_entries", "stream=width,height:frame=best_effort_timestamp_time",
        "-of", "json", "-i", source,
    ])
    info = json.loads(metadata)
    stream = info["streams"][0]
    times = [float(frame["best_effort_timestamp_time"]) for frame in info["frames"]]
    width, height = stream["width"], stream["height"]
    filters = []
    if crop:
        if not re.fullmatch(r"\d+:\d+:\d+:\d+", crop):
            raise ValueError("Use --crop WIDTH:HEIGHT:X:Y")
        w, h, x, y = map(int, crop.split(":"))
        if w <= 0 or h <= 0 or x + w > width or y + h > height:
            raise ValueError("Crop outside video area")
        filters.append(f"crop={crop}:exact=1")
        width, height = w, h
    if size:
        if not re.fullmatch(r"\d+x\d+", size):
            raise ValueError("Use --size WIDTHxHEIGHT")
        width, height = map(int, size.split("x"))
        filters.append(f"scale={width}:{height}:flags=bilinear")
    if not (320 <= width <= 16384 and 144 <= height <= 16384):
        raise ValueError("Unsupported guest size")
    filters.append(f"crop={width}:2:0:{height // 2 - 24}:exact=1")
    cmd = [
        "ffmpeg", "-nostdin", "-v", "error", "-protocol_whitelist", "file",
        "-noautorotate", "-i", source, "-map", "0:v:0", "-fps_mode", "passthrough",
        "-vf", ",".join(filters), "-pix_fmt", "rgb24", "-f", "rawvideo", "pipe:1",
    ]

    samples = []
    with subprocess.Popen(cmd, stdout=subprocess.PIPE) as process:
        for time in times:
            rows = process.stdout.read(width * 6)
            if len(rows) != width * 6:
                raise ValueError("Video ended before the last frame timestamp")
            code = decode(rows[:width * 3])
            if code is not None:
                samples.append((time, code))
        if process.stdout.read(1) or process.wait() != 0:
            raise ValueError("Frame count or decode error")
    return {"videoFrames": len(times), "matchedSamples": len(samples), "runs": analyze("video", samples)}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--log", type=Path, help="Private console.log from the optional QEMU probe")
    mode.add_argument("--video", type=Path, help="Existing local VM-only video, no rotation")
    parser.add_argument("--size", help="Original guest WIDTHxHEIGHT if the recording is scaled")
    parser.add_argument("--crop", help="VM display area WIDTH:HEIGHT:X:Y within a window-only recording")
    options = parser.parse_args()
    if options.log and (options.crop or options.size):
        parser.error("--crop and --size apply only to video")
    try:
        result = read_log(options.log) if options.log else read_video(options.video, options.size, options.crop)
    except (ValueError, IndexError, KeyError, OSError, subprocess.CalledProcessError) as error:
        parser.error(str(error))
    print(json.dumps(result, indent=2, allow_nan=False))
    if not any(run["distinctFramesPerSecond"] is not None for run in result["runs"]):
        raise SystemExit("No moving WinBridge marker found. No frame rate measured.")


if __name__ == "__main__":
    main()
