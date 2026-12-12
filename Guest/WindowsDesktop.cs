using System.ComponentModel;
using System.Drawing;
using System.Drawing.Imaging;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;

namespace WinBridge.Guest;

internal sealed class WindowsDesktop : IDesktop
{
    private readonly Automation automation = new();

    public WindowsDesktop()
    {
        // PER_MONITOR_AWARE_V2 keeps screenshots and clicks in the same physical pixel coordinates.
        SetProcessDpiAwarenessContext(-4);
    }

    public object Perform(DesktopAction action)
    {
        CheckDesktop();
        return action switch
        {
            DesktopAction.Screenshot => Capture(),
            DesktopAction.Click click => Click(click.X, click.Y),
            DesktopAction.TypeText text => Type(text.Text),
            _ => automation.Perform(action)
        };
    }

    internal static void CheckDesktop()
    {
        const uint readObjects = 1;
        const int nameInfo = 2;
        nint desktop = OpenInputDesktop(0, false, readObjects);
        if (desktop == 0)
            throw new GuestError("desktop_unavailable", "The interactive desktop is locked or unavailable.");
        try
        {
            var name = new StringBuilder(256);
            if (!GetUserObjectInformationW(desktop, nameInfo, name, name.Capacity * sizeof(char), out _) ||
                !name.ToString().Equals("Default", StringComparison.OrdinalIgnoreCase))
                throw new GuestError("desktop_unavailable", "Only the user desktop is supported.");
        }
        finally { CloseDesktop(desktop); }
    }

    private static object Capture()
    {
        int width = GetSystemMetrics(0);
        int height = GetSystemMetrics(1);
        if (width <= 0 || height <= 0 || (long)width * height > 32 * 1024 * 1024)
            throw new GuestError("invalid_display", "Primary display is unavailable or too large.");
        using var image = new Bitmap(width, height, PixelFormat.Format24bppRgb);
        using (var graphics = Graphics.FromImage(image))
            graphics.CopyFromScreen(0, 0, 0, 0, image.Size, CopyPixelOperation.SourceCopy);
        using var stream = new MemoryStream();
        image.Save(stream, ImageFormat.Png);
        if (stream.Length > 47 << 20)
            throw new GuestError("response_too_large", "Screenshot exceeds the response size limit.");
        return new { data = stream.ToArray(), width, height };
    }

    private static object Click(int x, int y)
    {
        int width = GetSystemMetrics(0);
        int height = GetSystemMetrics(1);
        if (x >= width || y >= height)
            throw GuestError.Invalid("Click outside the primary display.");
        const uint absoluteMove = 0x8001, leftDown = 2, leftUp = 4;
        Send([
            new Input
            {
                X = (int)(((long)x * 65536 + 32768) / width),
                Y = (int)(((long)y * 65536 + 32768) / height),
                MouseFlags = absoluteMove
            },
            new Input { MouseFlags = leftDown },
            new Input { MouseFlags = leftUp }
        ]);
        return new { x, y };
    }

    private static object Type(string text)
    {
        const int keyboard = 1;
        const uint unicode = 4, keyUp = 2;
        // Send UTF-16 down/up pairs. No clipboard writes or keyboard layout changes.
        var batch = new List<Input>(256);
        foreach (char code in text)
        {
            batch.Add(new Input { Kind = keyboard, Scan = code, KeyFlags = unicode });
            batch.Add(new Input { Kind = keyboard, Scan = code, KeyFlags = unicode | keyUp });
            if (batch.Count >= 256 && !char.IsHighSurrogate(code))
            {
                Send(batch.ToArray());
                batch.Clear();
            }
        }
        if (batch.Count != 0)
            Send(batch.ToArray());
        return new { utf16Units = text.Length };
    }

    private static void Send(Input[] events)
    {
        if (SendInput((uint)events.Length, events, Marshal.SizeOf<Input>()) != events.Length)
            throw new Win32Exception(Marshal.GetLastWin32Error(), "Input was blocked or only partially delivered.");
    }

    // INPUT union layout for Windows ARM64. The first 8 bytes are the type and alignment padding.
    [StructLayout(LayoutKind.Explicit, Size = 40)]
    private struct Input
    {
        [FieldOffset(0)] public int Kind;
        [FieldOffset(8)] public int X;
        [FieldOffset(12)] public int Y;
        [FieldOffset(20)] public uint MouseFlags;
        [FieldOffset(10)] public ushort Scan;
        [FieldOffset(12)] public uint KeyFlags;
    }

    [DllImport("user32.dll")]
    private static extern bool SetProcessDpiAwarenessContext(nint context);

    [DllImport("user32.dll")]
    private static extern nint OpenInputDesktop(uint flags, bool inherit, uint access);

    [DllImport("user32.dll")]
    private static extern bool CloseDesktop(nint desktop);

    [DllImport("user32.dll", CharSet = CharSet.Unicode, ExactSpelling = true)]
    private static extern bool GetUserObjectInformationW(nint obj, int index, StringBuilder value, int size, out int needed);

    [DllImport("user32.dll")]
    private static extern int GetSystemMetrics(int metric);

    [DllImport("user32.dll", SetLastError = true)]
    private static extern uint SendInput(uint count, [In] Input[] inputs, int size);
}
