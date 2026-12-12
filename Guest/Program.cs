using System.ComponentModel;
using System.Diagnostics;
using System.IO;
using System.Runtime.InteropServices;
using System.Security.Principal;
using Microsoft.Win32.SafeHandles;

namespace WinBridge.Guest;

internal static class Program
{
    private static int Main(string[] args)
    {
        using var user = WindowsIdentity.GetCurrent();
        bool elevated = new WindowsPrincipal(user).IsInRole(WindowsBuiltInRole.Administrator);
        int session = Process.GetCurrentProcess().SessionId;

        if (args is ["grant", var sid])
        {
            if (!Environment.UserInteractive || session <= 0 || !elevated || user.User?.Value != sid)
                return 10;

            // Setup runs once from trusted installation media. Never read RPC at this privilege.
            return PortSetup.Grant(user.User);
        }

        if (args.Length != 0 || !SessionPolicy.Allowed(Environment.UserInteractive, session, elevated))
            return 10;
        using var unique = new Mutex(true, @"Local\WinBridge.Guest", out bool created);
        if (!created)
            return 0;

        var endpoint = new Endpoint(new WindowsDesktop());
        while (true)
        {
            try
            {
                using var handle = CreateFileW(@"\\.\Global\" + PortSetup.Name, 0xC0000000, 0, 0, 3, 0, 0);
                if (handle.IsInvalid)
                    throw new Win32Exception(Marshal.GetLastWin32Error());
                using var port = new FileStream(handle, FileAccess.ReadWrite, bufferSize: 1, isAsync: false);
                Status("ready");
                while (true)
                {
                    try { endpoint.Serve(port, port); }
                    catch (IOException e) when ((e.HResult & 0xffff) is 38 or 995 or 1450)
                    {
                        // Vioserial reports EOF or insufficient resources when no host is connected.
                        // Keep this handle open so the next host connection can send immediately.
                    }
                    Thread.Sleep(50);
                }
            }
            catch (Exception error) when (error is IOException or Win32Exception or UnauthorizedAccessException)
            {
                var code = error is Win32Exception e ? e.NativeErrorCode : error.HResult & 0xffff;
                Status($"port error {code}");
                Thread.Sleep(2000);
            }
        }
    }

    private static void Status(string message)
    {
        // Store only the last transport state. Never log commands, text, or file contents.
        var directory = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "WinBridge");
        try
        {
            Directory.CreateDirectory(directory);
            File.WriteAllText(Path.Combine(directory, "guest-status.txt"), $"{DateTimeOffset.UtcNow:O} {message}\n");
        }
        catch (Exception e) when (e is UnauthorizedAccessException or IOException) { }
    }

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, ExactSpelling = true, SetLastError = true)]
    private static extern SafeFileHandle CreateFileW(
        string name, uint access, uint share, nint security, uint disposition, uint flags, nint template);
}
