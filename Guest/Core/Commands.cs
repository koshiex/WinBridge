using System.Diagnostics;
using System.IO;
using System.Text;

namespace WinBridge.Guest;

internal static class Commands
{
    public static object Run(Arguments args)
    {
        var info = new ProcessStartInfo(Files.LocalPath(args.Required("path"))) { UseShellExecute = false };
        if (args.Optional("workingDirectory") is { } directory)
        {
            if (!Directory.Exists(Files.LocalPath(directory)))
                throw GuestError.Invalid("workingDirectory must be an existing guest directory.");
            info.WorkingDirectory = directory;
        }
        foreach (var argument in args.Strings("arguments"))
            info.ArgumentList.Add(argument);
        using var process = Process.Start(info) ?? throw new GuestError("start_failed", "Application did not start.");
        return new { pid = process.Id };
    }

    public static object PowerShell(Arguments args)
    {
        string script = args.Required("script");
        int timeoutMs = (int)args.Number("timeoutMs", 1, 600_000, 30_000);
        string path = Path.Combine(Environment.SystemDirectory, @"WindowsPowerShell\v1.0\powershell.exe");
        return RunScript(path, script, timeoutMs).GetAwaiter().GetResult();
    }

    private static async Task<object> RunScript(string path, string script, int timeoutMs)
    {
        var utf8 = new UTF8Encoding(false);
        // Add-Type searches the process directory for assemblies. The self-contained
        // agent ships .NET DLLs incompatible with Windows PowerShell's .NET Framework.
        string profile = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
        var info = new ProcessStartInfo(path)
        {
            WorkingDirectory = profile.Length != 0 ? profile : Path.GetDirectoryName(path)!,
            UseShellExecute = false,
            CreateNoWindow = true,
            RedirectStandardInput = true,
            RedirectStandardOutput = true,
            RedirectStandardError = true,
            StandardInputEncoding = utf8,
            StandardOutputEncoding = utf8,
            StandardErrorEncoding = utf8
        };
        // Send the script through a pipe. Quoting and non-ASCII text never pass through argv.
        info.ArgumentList.Add("-NoLogo");
        info.ArgumentList.Add("-NoProfile");
        info.ArgumentList.Add("-NonInteractive");
        info.ArgumentList.Add("-Command");
        info.ArgumentList.Add(
            "$utf8 = [Text.UTF8Encoding]::new($false)\n" +
            "[Console]::InputEncoding = $utf8\n" +
            "[Console]::OutputEncoding = $utf8\n" +
            "$OutputEncoding = $utf8\n" +
            "& ([ScriptBlock]::Create([Console]::In.ReadToEnd()))");

        using var process = Process.Start(info) ?? throw new GuestError("start_failed", "PowerShell did not start.");
        using var deadline = new CancellationTokenSource(timeoutMs);
        var token = deadline.Token;
        try
        {
            var stdout = Drain(process.StandardOutput, token);
            var stderr = Drain(process.StandardError, token);
            await process.StandardInput.WriteAsync(script.AsMemory(), token);
            process.StandardInput.Close();
            await Task.WhenAll(process.WaitForExitAsync(token), stdout, stderr).WaitAsync(token);
            return new { stdout = stdout.Result, stderr = stderr.Result, exitCode = process.ExitCode };
        }
        catch (OperationCanceledException)
        {
            throw new GuestError("timeout", "PowerShell exceeded its time limit.");
        }
        finally
        {
            if (!process.HasExited)
            {
                try { process.Kill(entireProcessTree: true); }
                catch (InvalidOperationException) when (process.HasExited) { }
            }
        }
    }

    private static async Task<string> Drain(StreamReader reader, CancellationToken token)
    {
        const int limit = 4 << 20;
        char[] buffer = new char[4096];
        var text = new StringBuilder();
        bool overflow = false;
        int count;
        while ((count = await reader.ReadAsync(buffer.AsMemory(), token)) > 0)
        {
            overflow |= text.Length + count > limit;
            if (!overflow)
                text.Append(buffer, 0, count);
        }
        if (overflow)
            throw new GuestError("response_too_large", "PowerShell output exceeds 4 million characters per stream.");
        return text.ToString();
    }
}
