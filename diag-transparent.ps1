param([string]$OutPath = "$env:TEMP\transparent-test.png")

# 测试：给 DSH 窗口加 WS_EX_LAYERED + 全透明 alpha，让它在“不隐藏窗口”的情况下从画面消失，
# 抓一张屏幕图确认，然后恢复不透明并移除分层样式。
$ErrorActionPreference = 'Stop'

Add-Type -TypeDefinition @"
using System;
using System.Text;
using System.Runtime.InteropServices;
public static class Transp {
  public delegate bool EnumProc(IntPtr h, IntPtr l);
  [DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc cb, IntPtr l);
  [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int GetWindowText(IntPtr h, StringBuilder sb, int max);
  [DllImport("user32.dll")] public static extern int GetWindowLong(IntPtr h, int idx);
  [DllImport("user32.dll")] public static extern int SetWindowLong(IntPtr h, int idx, int value);
  [DllImport("user32.dll")] public static extern bool SetLayeredWindowAttributes(IntPtr h, uint colorKey, byte alpha, uint flags);
  public static IntPtr Find(string suffix) {
    IntPtr found = IntPtr.Zero;
    EnumWindows((h, l) => { var t = new StringBuilder(512); GetWindowText(h, t, 512); if (IsWindowVisible(h) && t.ToString().TrimEnd().EndsWith(suffix)) { found = h; return false; } return true; }, IntPtr.Zero);
    return found;
  }
  public const int GWL_EXSTYLE = -20;
  public const int WS_EX_LAYERED = 0x80000;
  public const uint LWA_ALPHA = 0x2;
}
"@

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

$hwnd = [Transp]::Find('DeepSeek Harness')
"hwnd=$hwnd"
if ($hwnd -eq [IntPtr]::Zero) { exit 1 }

$style = [Transp]::GetWindowLong($hwnd, [Transp]::GWL_EXSTYLE)
"exstyle before = 0x{0:X}" -f $style
$layered = [Transp]::SetWindowLong($hwnd, [Transp]::GWL_EXSTYLE, ($style -bor [Transp]::WS_EX_LAYERED))
"layered set = $layered"
$ok = [Transp]::SetLayeredWindowAttributes($hwnd, 0, 0, [Transp]::LWA_ALPHA)
"alpha 0 = $ok"
Start-Sleep -Milliseconds 300

$bounds = [System.Windows.Forms.SystemInformation]::VirtualScreen
$bmp = New-Object System.Drawing.Bitmap(600, 400)
$g = [System.Drawing.Graphics]::FromImage($bmp)
$g.CopyFromScreen(500, 300, 0, 0, (New-Object System.Drawing.Size(600, 400)))
$g.Dispose()
$sum = 0; $count = 0
for ($y = 0; $y -lt 400; $y += 8) { for ($x = 0; $x -lt 600; $x += 8) { $c = $bmp.GetPixel($x, $y); $sum += ($c.R + $c.G + $c.B) / 3; $count++ } }
"screenshot mean brightness (should differ from DSH UI): {0:0.0}" -f ($sum / $count)
$bmp.Save($OutPath, [System.Drawing.Imaging.ImageFormat]::Png)
"saved $OutPath"

[Transp]::SetLayeredWindowAttributes($hwnd, 0, 255, [Transp]::LWA_ALPHA) | Out-Null
[Transp]::SetWindowLong($hwnd, [Transp]::GWL_EXSTYLE, $style) | Out-Null
"restored, exstyle = 0x{0:X}" -f [Transp]::GetWindowLong($hwnd, [Transp]::GWL_EXSTYLE)
