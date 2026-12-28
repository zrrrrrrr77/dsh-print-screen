param([string]$OutDir = "$env:TEMP\dsh-hide-test")

# 诊断：隐藏前台 DSH 窗口后，屏幕要过多久才真的看不到它。
# 只用于本地排查。
$ErrorActionPreference = 'Stop'

Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
public static class HideProbe {
  [DllImport("user32.dll")] public static extern bool SetProcessDpiAwarenessContext(IntPtr ctx);
  [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
  [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);
  [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr hWnd);
  [DllImport("user32.dll")] public static extern bool IsZoomed(IntPtr hWnd);
  [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint pid);
}
"@
[HideProbe]::SetProcessDpiAwarenessContext([IntPtr](-4)) | Out-Null
Add-Type -AssemblyName System.Windows.Forms, System.Drawing

New-Item -ItemType Directory -Path $OutDir -Force | Out-Null

$hwnd = [HideProbe]::GetForegroundWindow()
$ownerPid = 0
[HideProbe]::GetWindowThreadProcessId($hwnd, [ref]$ownerPid) | Out-Null
$owner = Get-Process -Id $ownerPid -ErrorAction SilentlyContinue
"foreground: pid=$ownerPid process='$($owner.ProcessName)' hwnd=$hwnd"

if ($owner -eq $null -or $owner.ProcessName -ne 'DeepSeek Harness') {
  "前台不是 DSH，跳过（先把 DSH 窗口点到前台再跑）"
  exit 1
}

$bounds = [System.Windows.Forms.SystemInformation]::VirtualScreen
$bitmap = New-Object System.Drawing.Bitmap($bounds.Width, $bounds.Height)

function Save-Shot([string]$path) {
  $graphics = [System.Drawing.Graphics]::FromImage($bitmap)
  try {
    foreach ($screen in [System.Windows.Forms.Screen]::AllScreens) {
      $b = $screen.Bounds
      $graphics.CopyFromScreen($b.X, $b.Y, ($b.X - $bounds.Left), ($b.Y - $bounds.Top), $b.Size)
    }
  } finally { $graphics.Dispose() }
  $bitmap.Save($path, [System.Drawing.Imaging.ImageFormat]::Png)
}

$wasZoomed = [HideProbe]::IsZoomed($hwnd)
try {
  [HideProbe]::ShowWindow($hwnd, 0) | Out-Null   # SW_HIDE
  $sw = [Diagnostics.Stopwatch]::StartNew()
  foreach ($delay in @(0, 10, 25, 60)) {
    $wait = $delay - $sw.ElapsedMilliseconds
    if ($wait -gt 0) { Start-Sleep -Milliseconds $wait }
    Save-Shot (Join-Path $OutDir "hide-$delay.png")
    "captured at ~$($sw.ElapsedMilliseconds)ms (target $delay)"
  }
} finally {
  if ($wasZoomed) { [HideProbe]::ShowWindow($hwnd, 3) | Out-Null } else { [HideProbe]::ShowWindow($hwnd, 5) | Out-Null }
  [HideProbe]::SetForegroundWindow($hwnd) | Out-Null
  $bitmap.Dispose()
}
"done -> $OutDir"
