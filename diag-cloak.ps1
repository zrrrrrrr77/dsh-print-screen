param([string]$OutPath = "$env:TEMP\cloak-test.png")

# 测试：用 DWM 的 DWMWA_CLOAK 把 DSH 窗口“隐身”（不改变显示/激活状态），
# 抓一张屏幕图看它是否真的从画面上消失，然后再解除隐身。
$ErrorActionPreference = 'Stop'

Add-Type -TypeDefinition @"
using System;
using System.Text;
using System.Runtime.InteropServices;
public static class Cloak {
  public delegate bool EnumProc(IntPtr h, IntPtr l);
  [DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc cb, IntPtr l);
  [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int GetWindowText(IntPtr h, StringBuilder sb, int max);
  [DllImport("dwmapi.dll")] public static extern int DwmSetWindowAttribute(IntPtr h, int attr, ref int value, int size);
  [DllImport("dwmapi.dll")] public static extern int DwmGetWindowAttribute(IntPtr h, int attr, out int value, int size);
  public static IntPtr Find(string suffix) {
    IntPtr found = IntPtr.Zero;
    EnumWindows((h, l) => { var t = new StringBuilder(512); GetWindowText(h, t, 512); if (IsWindowVisible(h) && t.ToString().TrimEnd().EndsWith(suffix)) { found = h; return false; } return true; }, IntPtr.Zero);
    return found;
  }
  public static bool Set(IntPtr h, bool on) { int v = on ? 1 : 0; return DwmSetWindowAttribute(h, 13, ref v, 4) == 0; }
  public static int Get(IntPtr h) { int v = 0; DwmGetWindowAttribute(h, 14, out v, 4); return v; }
}
"@

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

$hwnd = [Cloak]::Find('DeepSeek Harness')
"hwnd=$hwnd cloaked(before)=$([Cloak]::Get($hwnd))"
if ($hwnd -eq [IntPtr]::Zero) { exit 1 }

"cloak on = $([Cloak]::Set($hwnd, $true))  cloaked=$([Cloak]::Get($hwnd))"
Start-Sleep -Milliseconds 250

$bounds = [System.Windows.Forms.SystemInformation]::VirtualScreen
$bmp = New-Object System.Drawing.Bitmap($bounds.Width, $bounds.Height)
$g = [System.Drawing.Graphics]::FromImage($bmp)
$g.CopyFromScreen($bounds.Left, $bounds.Top, 0, 0, $bounds.Size)
$g.Dispose()
$bmp.Save($OutPath, [System.Drawing.Imaging.ImageFormat]::Png)
$bmp.Dispose()
"saved $OutPath"

"cloak off = $([Cloak]::Set($hwnd, $false))  cloaked=$([Cloak]::Get($hwnd))"
