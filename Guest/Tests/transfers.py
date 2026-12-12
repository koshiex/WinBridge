"""Check CLI file replacement, empty and multi-chunk transfers on a test Windows VM."""

import json
import secrets
import subprocess
import tempfile
from pathlib import Path, PureWindowsPath

from bridge import Bridge, arguments


def main():
    options = arguments(__doc__)
    host = Bridge(options)

    def call(op, *args, expect_error=None):
        result = subprocess.run(
            [options.cli, op, options.vm, *args], capture_output=True, encoding="utf-8", timeout=90,
        )
        reply = json.loads(result.stdout)
        if expect_error:
            if (result.returncode == 0 or reply.get("ok") is not False
                    or reply.get("error", {}).get("code") != expect_error):
                raise RuntimeError(f"Expected {expect_error} for {op}")
            return
        if result.returncode != 0 or reply.get("ok") is not True:
            raise RuntimeError(f"{op} failed with {reply.get('error', {}).get('code')}")
        return reply["result"]["bytes"]

    # Use a random nonexistent name so a regression cannot start an installed app.
    name = "WinBridge-" + secrets.token_hex(16)
    call("run", name + ".exe", expect_error="invalid_arguments")
    # Only interpolate the generated ASCII name into scripts. Never splice in the guest's reply.
    folder = f"$dir = [IO.Path]::Combine([IO.Path]::GetTempPath(), '{name}')\n"
    directory = host.powershell(folder + "$ErrorActionPreference='Stop'; (New-Item -ItemType Directory -Path $dir).FullName")
    target = str(PureWindowsPath(directory) / "Проверка замены.bin")
    sizes = [1, 0, 1 << 20, (3 << 20) + 17]
    try:
        with tempfile.TemporaryDirectory() as temp:
            source = Path(temp, "upload.bin")
            for size in sizes:
                data = secrets.token_bytes(size)
                source.write_bytes(data)
                if call("put", source, target) != size:
                    raise RuntimeError("Wrong put size")
                copy = Path(temp, f"download-{size}.bin")
                if call("get", target, copy) != size or copy.read_bytes() != data:
                    raise RuntimeError("Round trip mismatch")
                if copy.stat().st_mode & 0o077:
                    raise RuntimeError("Downloaded file visible to other users")
    finally:
        # A nonempty directory after deleting our one file also catches leaked staging files.
        host.powershell(folder + """
            $ErrorActionPreference = 'Stop'
            [IO.File]::Delete([IO.Path]::Combine($dir, 'Проверка замены.bin'))
            [IO.Directory]::Delete($dir, $false)
        """)
    print(json.dumps({"ok": True, "replacedWithBytes": sizes, "absolutePathRequired": True}))


if __name__ == "__main__":
    main()
