param()

# 诊断：造一个“置顶窗口”盖住 DSH，跑一遍截图流程，看还原后 DSH 到底在置顶层上面还是下面。
$ErrorActionPreference = 'Stop'

Add-Type -TypeDefinition @"
using System;
using System.Text;
using System.Collections.Generic;
using System.Runtime.InteropServices;
public static class ZOrder {
  public delegate bool EnumProc(IntPtr h, IntPtr l);
  [DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc cb, IntPtr l);
  [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
  [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int GetWindowText(IntPtr h, StringBuilder sb, int max);
  public static List<string> Order() {
    var list = new List<string>();
    EnumWindows((h, l) => {
      if (!IsWindowVisible(h)) return true;
      var t = new StringBuilder(256); GetWindowText(h, t, 256);
      var s = t.ToString();
      if (s.Contains("DeepSeek") || s.Contains("CoverTest")) list.Add(s);
      return true;
    }, IntPtr.Zero);
    return list;
  }
}
"@

$coverScript = @'
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
$f = New-Object System.Windows.Forms.Form
$f.Text = 'CoverTest TOPMOST'
$f.TopMost = $true
$f.Width = 500; $f.Height = 300
$f.StartPosition = 'Manual'
$f.Left = 3900; $f.Top = 1200
$f.BackColor = [System.Drawing.Color]::FromArgb(30, 120, 30)
$f.Show()
[System.Windows.Forms.Application]::Run($f)
'@
$encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($coverScript))
$cover = Start-Process powershell.exe -ArgumentList @('-NoProfile', '-EncodedCommand', $encoded) -PassThru -WindowStyle Hidden
Start-Sleep -Milliseconds 1500

"--- before capture (top to bottom) ---"
[ZOrder]::Order() | ForEach-Object { "  $_" }

$dir = Split-Path -Parent $MyInvocation.MyCommand.Path
& powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$dir\diag-frame.ps1" 2>&1 | Select-Object -First 3
Start-Sleep -Milliseconds 1200

"--- after capture (top to bottom) ---"
[ZOrder]::Order() | ForEach-Object { "  $_" }

if (-not $cover.HasExited) { $cover.Kill() }
