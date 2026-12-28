param([string]$ShotPath = "$env:TEMP\overlay-render.png")

# 诊断：显示冻结窗口后，用 PrintWindow 把窗口内容抓下来，
# 确认「直接 BitBlt 绘制」有没有把桌面画面真正画出来（而不是黑屏）。
$ErrorActionPreference = 'Stop'

Add-Type -TypeDefinition @"
using System;
using System.Text;
using System.Runtime.InteropServices;
public static class OverlayProbe {
  public delegate bool EnumProc(IntPtr hWnd, IntPtr lParam);
  [DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc cb, IntPtr lParam);
  [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint pid);
  [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr hWnd);
  [DllImport("user32.dll")] public static extern bool PostMessage(IntPtr hWnd, uint msg, IntPtr wParam, IntPtr lParam);
  [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr hWnd, out RECT r);
  [DllImport("user32.dll")] public static extern bool PrintWindow(IntPtr hWnd, IntPtr hdc, uint flags);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int GetClassName(IntPtr h, StringBuilder sb, int max);
  public struct RECT { public int Left, Top, Right, Bottom; }
  public static IntPtr FormOf(uint target) {
    IntPtr found = IntPtr.Zero;
    EnumWindows((h, l) => {
      uint pid; GetWindowThreadProcessId(h, out pid);
      if (pid != target || !IsWindowVisible(h)) return true;
      var c = new StringBuilder(256); GetClassName(h, c, 256);
      if (c.ToString().StartsWith("WindowsForms10")) { found = h; return false; }
      return true;
    }, IntPtr.Zero);
    return found;
  }
}
"@

Add-Type -AssemblyName System.Drawing
$dir = Split-Path -Parent $MyInvocation.MyCommand.Path
$psi = New-Object System.Diagnostics.ProcessStartInfo
$psi.FileName = 'powershell.exe'
$psi.Arguments = "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$dir\helper.ps1`""
$psi.UseShellExecute = $false
$psi.RedirectStandardInput = $true
$psi.RedirectStandardOutput = $true
$psi.CreateNoWindow = $true
$helper = [System.Diagnostics.Process]::Start($psi)
$null = $helper.StandardOutput.ReadLine()

$out = "$env:TEMP\overlay-probe-shot.png"
$b64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($out))
$helper.StandardInput.WriteLine("1|0|0|$b64")
$helper.StandardInput.Flush()

$form = [IntPtr]::Zero
$sw = [Diagnostics.Stopwatch]::StartNew()
while ($sw.ElapsedMilliseconds -lt 8000) {
  $form = [OverlayProbe]::FormOf([uint32]$helper.Id)
  if ($form -ne [IntPtr]::Zero) { break }
  Start-Sleep -Milliseconds 20
}
"form after $($sw.ElapsedMilliseconds)ms"

if ($form -ne [IntPtr]::Zero) {
  Start-Sleep -Milliseconds 300
  $rect = [OverlayProbe+RECT]::new()
  [OverlayProbe]::GetWindowRect($form, [ref]$rect) | Out-Null
  $w = $rect.Right - $rect.Left
  $h = $rect.Bottom - $rect.Top
  $bmp = New-Object System.Drawing.Bitmap($w, $h)
  $g = [System.Drawing.Graphics]::FromImage($bmp)
  $hdc = $g.GetHdc()
  [OverlayProbe]::PrintWindow($form, $hdc, 2) | Out-Null
  $g.ReleaseHdc($hdc)
  $g.Dispose()
  $bmp.Save($ShotPath, [System.Drawing.Imaging.ImageFormat]::Png)
  $bmp.Dispose()
  "saved $ShotPath"
  [OverlayProbe]::PostMessage($form, 0x0100, [IntPtr]0x1B, [IntPtr]0) | Out-Null
}
$response = $helper.StandardOutput.ReadLine()
"response: $response"
$helper.StandardInput.WriteLine('exit')
$helper.StandardInput.Flush()
if (-not $helper.WaitForExit(3000)) { $helper.Kill() }
