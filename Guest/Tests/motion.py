"""Time guest mouse motion and composition. Use an idle, disposable Windows VM."""

import json
import math
from statistics import median

from bridge import Bridge, arguments, script


def distribution(samples: list[float]) -> dict:
    if not samples or any(x < 0 or not math.isfinite(x) for x in samples):
        raise ValueError("Missing or invalid timing samples")
    ordered = sorted(samples)
    return {
        "p50": round(median(ordered), 3),
        "p95": round(ordered[math.ceil(0.95 * len(ordered)) - 1], 3),
        "max": round(ordered[-1], 3),
    }


def summarize(samples: dict) -> dict:
    seconds = samples["elapsedMs"] / 1000
    cycles = len(samples["cycleMs"])
    if seconds <= 0 or not math.isfinite(seconds) or cycles < 1:
        raise ValueError("No motion interval")
    if any(len(samples[key]) != cycles for key in ("inputToFlushMs", "dispatchMs")):
        raise ValueError("Inconsistent sample lengths")

    def rate(field):
        start, end = samples[field]
        # Some guest drivers don't populate display counters. Never substitute a refresh rate.
        return round((end - start) / seconds, 2) if end > start else None

    return {
        "scope": "guest desktop only; host scanout and physical input latency are not measured",
        "pixels": [samples["width"], samples["height"]],
        "durationSeconds": round(seconds, 3),
        "moves": cycles,
        "moveCyclesPerSecond": round(cycles / seconds, 2),
        "guestDwmCompositionsPerSecond": rate("composed"),
        "guestDwmDisplayedPerSecond": rate("displayed"),
        "counterPairs": {field: samples[field] for field in ("composed", "displayed", "dropped", "missed")},
        "inputDispatchMs": distribution(samples["dispatchMs"]),
        "inputToFlushMs": distribution(samples["inputToFlushMs"]),
        "moveCycleMs": distribution(samples["cycleMs"]),
    }


def main():
    host = Bridge(arguments(__doc__))
    source = script("MotionProbe.cs")
    program = (
        "$ErrorActionPreference = 'Stop'\n"
        # Resolve .NET Framework explicitly. The self-contained agent also ships DLLs
        # with these names for .NET 10, which aren't valid references for PowerShell 5.
        "[Environment]::CurrentDirectory=$PSHOME\n"
        "Add-Type -AssemblyName System.Windows.Forms,System.Drawing\n"
        "$refs=@([System.ComponentModel.Component].Assembly.Location,"
        "[Drawing.Image].Assembly.Location,[Windows.Forms.Form].Assembly.Location)\n"
        "Add-Type -ReferencedAssemblies $refs "
        "-TypeDefinition @'\n" + source + "\n'@\n"
        "[WinBridgeMotion]::Measure() | ConvertTo-Json -Compress -Depth 4\n"
    )
    samples = json.loads(host.powershell(program, 60_000))
    print(json.dumps(summarize(samples), indent=2, allow_nan=False))


if __name__ == "__main__":
    main()
