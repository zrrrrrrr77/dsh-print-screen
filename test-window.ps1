$ErrorActionPreference = 'Stop'

# 安全的真实窗口回归：唯一目标名 + helper 临时副本 + SelfTest 固定裁剪。
# 不显示全屏冻结窗口，也不会匹配真实 DSH。
Add-Type -TypeDefinition @"
using System;
using System.Text;
using System.Collections.Generic;
using System.Runtime.InteropServices;
public static class WindowRegressionProbe {
  public delegate bool EnumProc(IntPtr hWnd, IntPtr lParam);
  [DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc cb, IntPtr lParam);
  [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint pid);
  [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr hWnd);
  [DllImport("user32.dll")] public static extern bool IsIconic(IntPtr hWnd);
  [DllImport("user32.dll")] public static extern bool IsZoomed(IntPtr hWnd);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int GetWindowText(IntPtr h, StringBuilder sb, int max);
  [DllImport("user32.dll")] public static extern int GetWindowLong(IntPtr hWnd, int index);
  public static List<IntPtr> VisibleOf(uint target) {
    var list = new List<IntPtr>();
    EnumWindows((h, l) => {
      uint pid; GetWindowThreadProcessId(h, out pid);
      if (pid == target && IsWindowVisible(h)) list.Add(h);
      return true;
    }, IntPtr.Zero);
    return list;
  }
  public static string TitleOf(IntPtr h) {
    var t = new StringBuilder(512); GetWindowText(h, t, 512); return t.ToString();
  }
  public static int ExStyleOf(IntPtr h) { return GetWindowLong(h, -20); }
}
"@

function Read-LineTimed {
  param($Proc, [int]$TimeoutMs = 20000)
  $task = $Proc.StandardOutput.ReadLineAsync()
  if (-not $task.Wait($TimeoutMs)) { throw "helper response timed out (${TimeoutMs}ms)" }
  return $task.Result
}

function Start-FakeWindow {
  param([string]$Title, [string]$State = 'Normal')
  $fakeScript = @'
Add-Type -AssemblyName System.Windows.Forms
$form = New-Object System.Windows.Forms.Form
$form.Text = '__TITLE__'
$form.StartPosition = [System.Windows.Forms.FormStartPosition]::Manual
$form.Location = New-Object System.Drawing.Point(-32000, -32000)
$form.Width = 420
$form.Height = 300
$form.ShowInTaskbar = $false
$form.Show()
$form.WindowState = [System.Windows.Forms.FormWindowState]::__STATE__
[System.Windows.Forms.Application]::Run($form)
'@
  $fakeScript = $fakeScript.Replace('__TITLE__', $Title.Replace("'", "''")).Replace('__STATE__', $State)
  $encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($fakeScript))
  $proc = Start-Process powershell.exe -ArgumentList @('-NoProfile', '-EncodedCommand', $encoded) -PassThru -WindowStyle Hidden
  $deadline = [DateTime]::Now.AddSeconds(8)
  while ([DateTime]::Now -lt $deadline) {
    foreach ($hwnd in @([WindowRegressionProbe]::VisibleOf([uint32]$proc.Id))) {
      if ([WindowRegressionProbe]::TitleOf($hwnd) -eq $Title) {
        return @{ Process = $proc; Hwnd = $hwnd; Title = $Title }
      }
    }
    Start-Sleep -Milliseconds 50
  }
  if (-not $proc.HasExited) { $proc.Kill() }
  throw "stand-in window not found: $Title"
}

function Test-WindowCase {
  param([string]$Name, [bool]$Browser, [bool]$ForceAlphaFailure = $false, [string]$WindowState = 'Normal')
  $target = "DSHReview${Name}7f3a91"
  $title = if ($Browser) { "会话 - $target - Google Chrome" } else { "Fake - $target" }
  $dir = Join-Path $env:TEMP ("dsh-window-test-" + [Guid]::NewGuid().ToString('N'))
  New-Item -ItemType Directory -Path $dir | Out-Null
  $fake = $null
  $helper = $null
  try {
    $source = Join-Path $PSScriptRoot 'helper.ps1'
    $text = [IO.File]::ReadAllText($source, [Text.Encoding]::UTF8).Replace('DeepSeek Harness', $target)
    if ($Browser) {
      $text = $text.Replace("@('chrome',", "@('powershell', 'chrome',")
      # 替身进程只是借用浏览器分支；把进程身份显式映射成标题所模拟的 Chrome。
      $text = $text.Replace('$browserPids[[uint32]$proc.Id] = $proc.ProcessName', '$browserPids[[uint32]$proc.Id] = ''chrome''')
    }
    if ($ForceAlphaFailure) {
      # 模拟 SetLayeredWindowAttributes 失败：helper 应退回 SW_HIDE，并在恢复时
      # 把之前写进去的 WS_EX_LAYERED 一并还原，不能把样式留在替身窗口上。
      $alphaCall = '$applied = [SnapDpi]::SetLayeredWindowAttributes($target.hwnd, 0, 0, 0x2)'
      if (-not $text.Contains($alphaCall)) { throw "helper alpha call marker not found" }
      $text = $text.Replace($alphaCall, '$applied = $false')
    }
    $helperPath = Join-Path $dir 'helper.ps1'
    [IO.File]::WriteAllText($helperPath, $text, (New-Object Text.UTF8Encoding($true)))
    $fake = Start-FakeWindow -Title $title -State $WindowState
    $styleBefore = [WindowRegressionProbe]::ExStyleOf([IntPtr]$fake.Hwnd)
    $iconicBefore = [WindowRegressionProbe]::IsIconic([IntPtr]$fake.Hwnd)
    $zoomedBefore = [WindowRegressionProbe]::IsZoomed([IntPtr]$fake.Hwnd)

    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = 'powershell.exe'
    $psi.Arguments = "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$helperPath`""
    $psi.UseShellExecute = $false
    $psi.RedirectStandardInput = $true
    $psi.RedirectStandardOutput = $true
    $psi.CreateNoWindow = $true
    $helper = [System.Diagnostics.Process]::Start($psi)
    $ready = Read-LineTimed -Proc $helper
    if ($ready -ne 'ready') { throw "unexpected helper ready line: $ready" }
    $outPath = Join-Path $dir 'shot.png'
    $b64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($outPath))
    $helper.StandardInput.WriteLine("1|1|0|$b64||1")
    $helper.StandardInput.Flush()
    $response = Read-LineTimed -Proc $helper
    if ($response -ne '1|ok|1|0') { throw "$Name unexpected response: $response" }
    Start-Sleep -Milliseconds 100
    if (-not [WindowRegressionProbe]::IsWindowVisible([IntPtr]$fake.Hwnd)) {
      throw "$Name stand-in stayed hidden after restore"
    }
    $iconicAfter = [WindowRegressionProbe]::IsIconic([IntPtr]$fake.Hwnd)
    $zoomedAfter = [WindowRegressionProbe]::IsZoomed([IntPtr]$fake.Hwnd)
    if ($iconicAfter -ne $iconicBefore -or $zoomedAfter -ne $zoomedBefore) {
      throw "$Name restored with a different window state: iconic $iconicBefore -> $iconicAfter, zoomed $zoomedBefore -> $zoomedAfter"
    }
    if (-not (Test-Path -LiteralPath $outPath)) { throw "$Name did not produce PNG" }
    $styleAfter = [WindowRegressionProbe]::ExStyleOf([IntPtr]$fake.Hwnd)
    if (($styleBefore -band 0x80000) -ne ($styleAfter -band 0x80000)) {
      throw "$Name left the stand-in layered after restore: 0x$('{0:X8}' -f $styleBefore) -> 0x$('{0:X8}' -f $styleAfter)"
    }
    Write-Output "ok - $Name real window hide/restore, reply=$response"
  } finally {
    if ($null -ne $helper) {
      try { $helper.StandardInput.WriteLine('exit'); $helper.StandardInput.Flush() } catch { }
      if (-not $helper.WaitForExit(3000)) { try { $helper.Kill() } catch { } }
    }
    if ($null -ne $fake -and -not $fake.Process.HasExited) { try { $fake.Process.Kill() } catch { } }
    Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
  }
}

Test-WindowCase -Name 'Browser' -Browser $true
Test-WindowCase -Name 'Desktop' -Browser $false
Test-WindowCase -Name 'AlphaFailure' -Browser $false -ForceAlphaFailure $true
Test-WindowCase -Name 'MinimizedBrowser' -Browser $true -WindowState 'Minimized'
