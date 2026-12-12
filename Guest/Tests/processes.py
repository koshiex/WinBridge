"""Verify process launch directories and PowerShell results on an interactive WinBridge VM."""

import json
import secrets
from pathlib import PureWindowsPath

from bridge import Bridge, arguments


def main():
    host = Bridge(arguments(__doc__))
    result = host.rpc("powershell", script="Write-Output 'проверка'; exit 23")
    if result["exitCode"] != 23 or result["stdout"].strip() != "проверка" or result["stderr"]:
        raise RuntimeError("PowerShell did not return the explicit exit code and UTF-8 output")

    info = json.loads(host.powershell("""
        $ErrorActionPreference = 'Stop'
        Add-Type -TypeDefinition 'public class WBCompile { public System.Timers.Timer Timer; }' -ReferencedAssemblies 'System.dll'
        [pscustomobject]@{
            shell = Join-Path $PSHOME 'powershell.exe'
            profileDir = [Environment]::GetFolderPath('UserProfile')
            cwd = [Environment]::CurrentDirectory
            tempDir = [IO.Path]::GetTempPath()
        } | ConvertTo-Json -Compress
    """))
    if PureWindowsPath(info["cwd"]) != PureWindowsPath(info["profileDir"]):
        raise RuntimeError("PowerShell did not start in the user profile")

    name = f"WinBridge-{secrets.token_hex(16)}.txt"
    # Build the command only from the generated ASCII name, without interpolating guest paths.
    target = f"$outFile = [IO.Path]::Combine([IO.Path]::GetTempPath(), '{name}')\n"
    launch = target + "[IO.File]::WriteAllText($outFile, [Environment]::CurrentDirectory)"
    host.rpc("run", path=info["shell"], workingDirectory=info["tempDir"], arguments=[
        "-NoLogo", "-NoProfile", "-NonInteractive", "-WindowStyle", "Hidden", "-Command", launch,
    ])
    value = host.powershell(target + """
        $ErrorActionPreference = 'Stop'
        try {
            for ($i = 0; $i -lt 150; $i++) {
                if ([IO.File]::Exists($outFile)) {
                    try { $text = [IO.File]::ReadAllText($outFile) } catch [IO.IOException] { $text = '' }
                    if ($text) { return $text }
                }
                Start-Sleep -Milliseconds 100
            }
            throw 'No reply from working directory probe'
        } finally { [IO.File]::Delete($outFile) }
    """)
    if PureWindowsPath(value) != PureWindowsPath(info["tempDir"]):
        raise RuntimeError("Child process did not start in the requested workingDirectory")
    print(json.dumps({"ok": True, "exitCode": result["exitCode"], "profile": True,
                      "addType": True, "workingDirectory": True}))


if __name__ == "__main__":
    main()
