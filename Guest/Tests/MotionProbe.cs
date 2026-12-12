// Loaded in a disposable guest by motion.py using Windows PowerShell 5.1 Add-Type.
// Keep compatible with the .NET Framework compiler. No input is sent to macOS.
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.Runtime.InteropServices;
using System.Windows.Forms;

public sealed class WinBridgeMotion : Form
{
    // DWM_TIMING_INFO uses one-byte packing in dwmapi.h. Its counters span the guest desktop.
    [StructLayout(LayoutKind.Sequential, Pack = 1)]
    public struct Timing
    {
        public uint size, refreshNumerator, refreshDenominator;
        public ulong refreshPeriod;
        public uint composeNumerator, composeDenominator;
        public ulong vblank, refresh;
        public uint dxRefresh;
        public ulong compositionTime, frame;
        public uint dxPresent;
        public ulong refreshFrame, submitted;
        public uint dxSubmitted;
        public ulong confirmed;
        public uint dxConfirmed;
        public ulong refreshConfirmed;
        public uint dxRefreshConfirmed;
        public ulong late;
        public uint outstanding;
        public ulong displayed, displayedTime, displayedRefresh, complete, completeTime, pending, pendingTime;
        public ulong framesDisplayed, framesComplete, framesPending, framesAvailable, dropped, missed;
        public ulong nextDisplayed, nextPresented, refreshesDisplayed, refreshesPresented, refreshStarted;
        public ulong pixelsReceived, pixelsDrawn, buffersEmpty;
    }

    [StructLayout(LayoutKind.Explicit, Size = 40)]
    private struct MousePacket
    {
        [FieldOffset(0)] public uint type;
        [FieldOffset(8)] public int x;
        [FieldOffset(12)] public int y;
        [FieldOffset(20)] public uint flags;
        [FieldOffset(32)] public IntPtr tag;
    }

    [DllImport("dwmapi.dll")]
    private static extern int DwmGetCompositionTimingInfo(IntPtr window, ref Timing timing);
    [DllImport("dwmapi.dll")]
    private static extern int DwmFlush();
    [DllImport("user32.dll")]
    private static extern uint SendInput(uint count, ref MousePacket input, int size);
    [DllImport("user32.dll")]
    private static extern IntPtr GetMessageExtraInfo();
    [DllImport("user32.dll")]
    private static extern uint MsgWaitForMultipleObjectsEx(uint count, IntPtr handles, uint waitMs, uint mask, uint flags);
    [DllImport("user32.dll")]
    private static extern IntPtr SetThreadDpiAwarenessContext(IntPtr context);

    private static readonly IntPtr Marker = new IntPtr(0x57424d);
    private static readonly double TickMs = 1000.0 / Stopwatch.Frequency;
    private Point expectedClient;
    private int movesSeen;
    private long lastTag;
    private long received;
    private int sequence;
    private int direction = 1;

    protected override void WndProc(ref Message message)
    {
        const int mouseMove = 0x200;
        if (message.Msg == mouseMove)
        {
            movesSeen++;
            lastTag = GetMessageExtraInfo().ToInt64();
            // WinForms may have cleared the extra info before dispatch. Always require
            // the exact target in client coordinates, distinct from the preceding position.
            long position = message.LParam.ToInt64();
            var actual = new Point((short)position, (short)(position >> 16));
            if (received == 0 && actual == expectedClient && (lastTag == 0 || lastTag == Marker.ToInt64()))
                received = Stopwatch.GetTimestamp();
        }
        base.WndProc(ref message);
    }

    protected override void OnPaint(PaintEventArgs e)
    {
        e.Graphics.Clear(Color.MidnightBlue);
        // A frame code helps independent host-side captures identify repeated motion frames.
        e.Graphics.FillRectangle(Brushes.DeepPink, 2, 28, 12, 88);
        e.Graphics.FillRectangle(Brushes.Gold, 306, 28, 12, 88);
        for (int i = 0; i < 16; i++)
            e.Graphics.FillRectangle((sequence & (1 << i)) != 0 ? Brushes.White : Brushes.Teal,
                i * 18 + 16, 28, 16, 88);
    }

    private static Timing Sample()
    {
        Timing sample = new Timing();
        sample.size = (uint)Marshal.SizeOf(typeof(Timing));
        Marshal.ThrowExceptionForHR(DwmGetCompositionTimingInfo(IntPtr.Zero, ref sample));
        return sample;
    }

    private long Step(Rectangle screen, Rectangle workspace, out double delivery, out double flush)
    {
        if (Left + direction * 6 < workspace.Left || Right + direction * 6 > workspace.Right)
            direction = -direction;
        int next = Left + direction * 6;
        MousePacket move = new MousePacket();
        move.x = (int)(((long)(next + Width / 2) * 65536 + 32768) / screen.Width);
        move.y = (int)(((long)(Top + Height / 2) * 65536 + 32768) / screen.Height);
        move.flags = 0xA001; // Absolute mouse move without coalescing. Never click or type.
        move.tag = Marker;
        expectedClient = new Point(next - Left + Width / 2, Height / 2);
        received = 0;
        long start = Stopwatch.GetTimestamp();
        if (SendInput(1, ref move, Marshal.SizeOf(typeof(MousePacket))) != 1)
            throw new InvalidOperationException("Guest input unavailable");
        while (received == 0)
        {
            Application.DoEvents();
            if (received != 0)
                break;
            if (IsDisposed || (Stopwatch.GetTimestamp() - start) * TickMs > 750)
                throw new TimeoutException(String.Format("Move {0} not received. Bounds {1}, cursor {2}, events {3}, tag {4:x}", sequence, Bounds, Cursor.Position, movesSeen, lastTag));
            MsgWaitForMultipleObjectsEx(0, IntPtr.Zero, 15, 0x04ff, 4);
        }
        sequence++;
        Left = next;
        Refresh();
        Marshal.ThrowExceptionForHR(DwmFlush());
        long end = Stopwatch.GetTimestamp();
        delivery = (received - start) * TickMs;
        flush = (end - start) * TickMs;
        return end;
    }

    public static object Measure()
    {
        IntPtr oldDpi = SetThreadDpiAwarenessContext(new IntPtr(-4));
        Point oldCursor = Cursor.Position;
        try
        {
            Rectangle screen = Screen.PrimaryScreen.Bounds;
            Rectangle area = Screen.PrimaryScreen.WorkingArea;
            var dispatch = new List<double>();
            var flush = new List<double>();
            var periods = new List<double>();
            using (var form = new WinBridgeMotion())
            {
                form.FormBorderStyle = FormBorderStyle.None;
                form.DoubleBuffered = true;
                form.ShowInTaskbar = false;
                form.TopMost = true;
                form.StartPosition = FormStartPosition.Manual;
                form.Bounds = new Rectangle(area.Left + 18, (screen.Height - 144) / 2, 320, 144);
                form.Show();
                Application.DoEvents();
                Sample();
                double deliveryMs, flushMs;
                for (int i = 0; i < 12; i++)
                    form.Step(screen, area, out deliveryMs, out flushMs);

                Timing before = Sample();
                long start = Stopwatch.GetTimestamp(), previous = start;
                while ((previous - start) * TickMs < 6000)
                {
                    long end = form.Step(screen, area, out deliveryMs, out flushMs);
                    dispatch.Add(deliveryMs);
                    flush.Add(flushMs);
                    periods.Add((end - previous) * TickMs);
                    previous = end;
                    if (periods.Count > 10000)
                        throw new InvalidOperationException("DwmFlush is not pacing the requested work");
                }
                Timing after = Sample();
                return new {
                    width = screen.Width,
                    height = screen.Height,
                    elapsedMs = (previous - start) * TickMs,
                    composed = new ulong[] {before.frame, after.frame},
                    displayed = new ulong[] {before.framesDisplayed, after.framesDisplayed},
                    dropped = new ulong[] {before.dropped, after.dropped},
                    missed = new ulong[] {before.missed, after.missed},
                    dispatchMs = dispatch.ToArray(),
                    inputToFlushMs = flush.ToArray(),
                    cycleMs = periods.ToArray()
                };
            }
        }
        finally
        {
            Cursor.Position = oldCursor;
            if (oldDpi != IntPtr.Zero)
                SetThreadDpiAwarenessContext(oldDpi);
        }
    }
}
