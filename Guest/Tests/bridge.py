"""Black-box integration helpers. Use only with a disposable, signed-in Windows VM."""

import argparse
import json
import subprocess
from pathlib import Path


def arguments(description: str) -> argparse.Namespace:
    parser = argparse.ArgumentParser(description=description)
    parser.add_argument("vm", help="Name of a disposable, signed-in WinBridge VM")
    parser.add_argument("--cli", default="winbridge", help="Path to the WinBridge CLI")
    return parser.parse_args()


class Bridge:
    def __init__(self, options: argparse.Namespace):
        self.prefix = [options.cli, "rpc", options.vm]

    def rpc(self, op: str, **fields) -> dict:
        payload = json.dumps({"op": op, "args": fields}, ensure_ascii=False)
        timeout = max(45, fields.get("timeoutMs", 0) / 1000 + 15)
        result = subprocess.run(
            [*self.prefix, "-"], input=payload, capture_output=True, encoding="utf-8", timeout=timeout,
        )
        try:
            reply = json.loads(result.stdout)
        except json.JSONDecodeError as error:
            raise RuntimeError(f"{op} failed with CLI exit {result.returncode}") from error
        if result.returncode or reply.get("ok") is not True:
            details = reply.get("error", {})
            raise RuntimeError(f"{op} failed: {details.get('code')} {details.get('message')}")
        return reply["result"]

    def powershell(self, script: str, timeout_ms: int = 30_000) -> str:
        result = self.rpc("powershell", script=script, timeoutMs=timeout_ms)
        if result["exitCode"] != 0 or result["stderr"].strip():
            raise RuntimeError(f"PowerShell exit {result['exitCode']}: {result['stderr'][:800]}")
        return result["stdout"].strip()


def script(name: str) -> str:
    return Path(__file__).with_name(name).read_text(encoding="utf-8")
