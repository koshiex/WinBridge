$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes, System.Drawing
Add-Type -ReferencedAssemblies ([Drawing.Image].Assembly.Location) -TypeDefinition @'
using System;
using System.Drawing;
using System.Runtime.InteropServices;
public static class TrayProbe {
    [DllImport("user32.dll")]
    public static extern IntPtr SetThreadDpiAwarenessContext(IntPtr context);

    static int Luma(Color p) { return (p.R + 2 * p.G + p.B) / 4; }

    public static int Ink(Bitmap b, Rectangle r) {
        int background = Luma(b.GetPixel(r.Left, r.Top)), count = 0;
        for (int y = r.Top; y < r.Bottom; y++)
            for (int x = r.Left; x < r.Right; x++)
                if (Math.Abs(Luma(b.GetPixel(x, y)) - background) >= 48) count++;
        return count;
    }
}
'@

# UI Automation reports physical pixels. Capture the very same pixels at non-100% DPI.
$previous = [TrayProbe]::SetThreadDpiAwarenessContext([IntPtr](-4))
if (!$previous.ToInt64()) { throw 'Cannot select per-monitor DPI awareness' }
try {
    $element = [Windows.Automation.AutomationElement]
    $taskbar = $element::RootElement.FindFirst([Windows.Automation.TreeScope]::Children,
        [Windows.Automation.PropertyCondition]::new($element::ClassNameProperty, 'Shell_TrayWnd'))
    if (!$taskbar) { throw 'No primary Windows taskbar' }
    $buttons = $taskbar.FindAll([Windows.Automation.TreeScope]::Descendants,
        [Windows.Automation.PropertyCondition]::new($element::AutomationIdProperty, 'SystemTrayIcon'))
    # Capture the entire composited taskbar in a single blit. Reading one button
    # at a time can show glyphs which are missing in the desktop scanout.
    $bar = $taskbar.Current.BoundingRectangle
    $bitmap = [Drawing.Bitmap]::new([int]$bar.Width, [int]$bar.Height)
    $graphics = [Drawing.Graphics]::FromImage($bitmap)
    try {
        $graphics.CopyFromScreen([int]$bar.Left, [int]$bar.Top, 0, 0, $bitmap.Size)
    } finally { $graphics.Dispose() }

    $samples = foreach ($button in $buttons) {
        $info = $button.Current
        $rect = $info.BoundingRectangle
        # The narrow Show Desktop target has no glyph by design.
        if ($info.IsOffscreen -or $rect.IsEmpty -or $info.ClassName -eq 'SystemTray.ShowDesktopButton' -or
            $info.ClassName -notlike 'SystemTray.*Button*') {
            continue
        }
        # Ignore the edges of the taskbar and borders between adjacent icons.
        $dx = [int]($rect.Width / 10)
        $dy = [int]($rect.Height / 6)
        $w = [int]$rect.Width - 2 * $dx
        $h = [int]$rect.Height - 2 * $dy
        if ($w -le 0 -or $h -le 0) { continue }
        $left = [int]($rect.Left - $bar.Left) + $dx
        $top = [int]($rect.Top - $bar.Top) + $dy
        $region = [Drawing.Rectangle]::new($left, $top, $w, $h)
        $ink = [TrayProbe]::Ink($bitmap, $region)
        # A hover can restore just a small part of a glyph. Compare its area
        # against an isolated redraw, never use that redraw as the actual frame.
        $tile = [Drawing.Bitmap]::new($w, $h)
        try {
            $graphics = [Drawing.Graphics]::FromImage($tile)
            try {
                $graphics.CopyFromScreen([int]$rect.Left + $dx, [int]$rect.Top + $dy, 0, 0, $tile.Size)
            } finally { $graphics.Dispose() }
            $reference = [TrayProbe]::Ink($tile, [Drawing.Rectangle]::new(0, 0, $w, $h))
        } finally { $tile.Dispose() }
        [pscustomobject]@{
            button = $info.ClassName
            x = [int]$bar.Left + $left
            y = [int]$bar.Top + $top
            width = $w
            height = $h
            ink = $ink
            reference = $reference
        }
    }
    ConvertTo-Json -InputObject @($samples) -Compress
} finally {
    if ($bitmap) { $bitmap.Dispose() }
    [void][TrayProbe]::SetThreadDpiAwarenessContext($previous)
}
