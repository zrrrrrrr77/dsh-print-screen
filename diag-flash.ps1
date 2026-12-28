param([string]$OutLog = "$env:TEMP\flash-probe.txt")

# 诊断：跑一次截图流程，同时每 30ms 采样屏幕中心区域的平均亮度，
# 找出“白屏闪烁”（整块区域接近纯白）的那几帧。
$ErrorActionPreference = 'Stop'

Add-Type -ReferencedAssemblies System.Drawing -TypeDefinition @"
using System;
using System.Drawing;
using System.Runtime.InteropServices;
public static class FlashProbe {
  [DllImport("user32.dll")] public static extern IntPtr GetDC(IntPtr h);
  [DllImport("user32.dll")] public static extern int ReleaseDC(IntPtr h, IntPtr dc);
  [DllImport("gdi32.dll")] public static extern IntPtr CreateCompatibleDC(IntPtr dc);
  [DllImport("gdi32.dll")] public static extern IntPtr SelectObject(IntPtr dc, IntPtr o);
  [DllImport("gdi32.dll")] public static extern bool BitBlt(IntPtr d, int x, int y, int w, int h, IntPtr s, int sx, int sy, int rop);
  [DllImport("gdi32.dll")] public static extern bool DeleteDC(IntPtr dc);
  [DllImport("gdi32.dll")] public static extern IntPtr CreateCompatibleBitmap(IntPtr dc, int w, int h);
  [DllImport("gdi32.dll")] public static extern bool DeleteObject(IntPtr o);
  public static double Brightness(int x, int y, int w, int h) {
    IntPtr screen = GetDC(IntPtr.Zero);
    IntPtr mem = CreateCompatibleDC(screen);
    IntPtr bmp = CreateCompatibleBitmap(screen, w, h);
    IntPtr old = SelectObject(mem, bmp);
    BitBlt(mem, 0, 0, w, h, screen, x, y, 0x00CC0020);
    double sum = 0; int count = 0;
    using (var g = Graphics.FromHdc(mem)) {
      // 稀疏采样
      for (int yy = 0; yy < h; yy += 12) for (int xx = 0; xx < w; xx += 12) {
        var c = g.GetPixel(xx, yy);
        sum += (c.R + c.G + c.B) / 3.0; count++;
      }
    }
    SelectObject(mem, old); DeleteObject(bmp); DeleteDC(mem); ReleaseDC(IntPtr.Zero, screen);
    return count == 0 ? 0 : sum / count;
  }
}
"@

$dir = Split-Path -Parent $MyInvocation.MyCommand.Path
$proc = Start-Process powershell -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "$dir\diag-frame.ps1") -PassThru -WindowStyle Hidden
$lines = New-Object System.Collections.ArrayList
$sw = [Diagnostics.Stopwatch]::StartNew()
while ($sw.ElapsedMilliseconds -lt 4500) {
  try {
    $b = [FlashProbe]::Brightness(3200, 800, 600, 400)
    [void]$lines.Add(("{0,5}ms brightness={1:0.0}" -f $sw.ElapsedMilliseconds, $b))
  } catch { }
  Start-Sleep -Milliseconds 30
}
if (-not $proc.HasExited) { $proc.Kill() }
$lines | Set-Content -Path $OutLog -Encoding UTF8
$white = $lines | Where-Object { [double]($_ -replace '.*brightness=', '') -gt 240 }
"total samples: $($lines.Count)"
"white frames (>240): $($white.Count)"
$white | Select-Object -First 10 | ForEach-Object { $_ }
Get-Content $OutLog | Select-Object -Last 8
