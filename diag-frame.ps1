param([string]$DumpPath = "$env:TEMP\dsh-screenshot-last-frame.png")

# 诊断：让助手以「隐藏 DSH」模式抓一帧，然后按 Esc 取消。
# 助手会把整张冻结画面存到 %TEMP%\dsh-screenshot-last-frame.png，
# 用来确认 DSH 窗口到底有没有被截进画面。
$ErrorActionPreference = 'Stop'

Add-Type -TypeDefinition @"
using System;
using System.Text;
using System.Runtime.InteropServices;
public static class FrameProbe {
  public delegate bool EnumProc(IntPtr hWnd, IntPtr lParam);
  [DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc cb, IntPtr lParam);
  [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint pid);
  [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr hWnd);
  [DllImport("user32.dll")] public static extern bool PostMessage(IntPtr hWnd, uint msg, IntPtr wParam, IntPtr lParam);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int GetClassName(IntPtr h, StringBuilder sb, int max);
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

if (Test-Path $DumpPath) { Remove-Item $DumpPath -Force }
$dir = Split-Path -Parent $MyInvocation.MyCommand.Path
$psi = New-Object System.Diagnostics.ProcessStartInfo
$psi.FileName = 'powershell.exe'
$psi.Arguments = "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$dir\helper.ps1`""
$psi.UseShellExecute = $false
$psi.RedirectStandardInput = $true
$psi.RedirectStandardOutput = $true
$psi.CreateNoWindow = $true
$helper = [System.Diagnostics.Process]::Start($psi)
$null = $helper.StandardOutput.ReadLine()   # ready

$out = "$env:TEMP\frame-probe-shot.png"
$b64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($out))
$helper.StandardInput.WriteLine("1|1|0|$b64")
$helper.StandardInput.Flush()

$form = [IntPtr]::Zero
$sw = [Diagnostics.Stopwatch]::StartNew()
while ($sw.ElapsedMilliseconds -lt 8000) {
  $form = [FrameProbe]::FormOf([uint32]$helper.Id)
  if ($form -ne [IntPtr]::Zero) { break }
  Start-Sleep -Milliseconds 25
}
"overlay after $($sw.ElapsedMilliseconds)ms"
if ($form -ne [IntPtr]::Zero) {
  Start-Sleep -Milliseconds 250
  [FrameProbe]::PostMessage($form, 0x0100, [IntPtr]0x1B, [IntPtr]0) | Out-Null   # VK_ESCAPE
}
$response = $helper.StandardOutput.ReadLine()
"response: $response"
Start-Sleep -Milliseconds 2500
$helper.StandardInput.WriteLine('exit')
$helper.StandardInput.Flush()
if (-not $helper.WaitForExit(3000)) { $helper.Kill() }
if (Test-Path $DumpPath) { "dump: $DumpPath ($((Get-Item $DumpPath).Length) bytes)" } else { "dump missing" }
