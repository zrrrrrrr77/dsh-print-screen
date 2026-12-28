param()

# 诊断：用和 helper 一样的调用序列隐藏/还原 DSH 窗口，记录每一步的窗口状态，
# 看还原后窗口是不是变成了「最小化」或丢了前台。
$ErrorActionPreference = 'Stop'

Add-Type -TypeDefinition @"
using System;
using System.Text;
using System.Collections.Generic;
using System.Runtime.InteropServices;
public static class RestoreProbe {
  public delegate bool EnumProc(IntPtr h, IntPtr l);
  [DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc cb, IntPtr l);
  [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
  [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
  [DllImport("user32.dll")] public static extern bool IsZoomed(IntPtr h);
  [DllImport("user32.dll")] public static extern bool IsIconic(IntPtr h);
  [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int n);
  [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
  [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
  [DllImport("user32.dll")] public static extern bool GetWindowPlacement(IntPtr h, ref WINDOWPLACEMENT p);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int GetWindowText(IntPtr h, StringBuilder sb, int max);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int GetClassName(IntPtr h, StringBuilder sb, int max);
  [DllImport("dwmapi.dll")] public static extern int DwmSetWindowAttribute(IntPtr h, int attr, ref int value, int size);
  public struct POINT { public int X, Y; }
  public struct RECT { public int Left, Top, Right, Bottom; }
  public struct WINDOWPLACEMENT {
    public int length; public int flags; public int showCmd;
    public POINT ptMinPosition; public POINT ptMaxPosition; public RECT rcNormalPosition;
  }
  public static List<IntPtr> DshWindows() {
    var list = new List<IntPtr>();
    EnumWindows((h, l) => {
      if (!IsWindowVisible(h)) return true;
      var t = new StringBuilder(512); GetWindowText(h, t, 512);
      if (t.ToString().TrimEnd().EndsWith("DeepSeek Harness")) list.Add(h);
      return true;
    }, IntPtr.Zero);
    return list;
  }
  public static string State(IntPtr h) {
    var p = new WINDOWPLACEMENT(); p.length = Marshal.SizeOf(typeof(WINDOWPLACEMENT));
    GetWindowPlacement(h, ref p);
    var t = new StringBuilder(256); GetWindowText(h, t, 256);
    var c = new StringBuilder(256); GetClassName(h, c, 256);
    return string.Format("class={0} title='{1}' visible={2} iconic={3} zoomed={4} showCmd={5} fg={6}",
      c, t.ToString(), IsWindowVisible(h), IsIconic(h), IsZoomed(h), p.showCmd, GetForegroundWindow() == h);
  }
}
"@

$windows = [RestoreProbe]::DshWindows()
"found windows: $($windows.Count)"
foreach ($h in $windows) { "  before: " + [RestoreProbe]::State($h) }

$saved = @()
foreach ($h in $windows) {
  $saved += @{ hwnd = $h; zoomed = [RestoreProbe]::IsZoomed($h) }
  $flag = 1
  [RestoreProbe]::DwmSetWindowAttribute($h, 3, [ref]$flag, 4) | Out-Null
  [RestoreProbe]::ShowWindow($h, 0) | Out-Null
}
Start-Sleep -Milliseconds 300
foreach ($entry in $saved) { "  hidden: " + [RestoreProbe]::State($entry.hwnd) }

foreach ($entry in $saved) {
  if ($entry.zoomed) { [RestoreProbe]::ShowWindow($entry.hwnd, 3) | Out-Null }
  else { [RestoreProbe]::ShowWindow($entry.hwnd, 5) | Out-Null }
  $flag = 0
  [RestoreProbe]::DwmSetWindowAttribute($entry.hwnd, 3, [ref]$flag, 4) | Out-Null
}
Start-Sleep -Milliseconds 400
foreach ($entry in $saved) { "  restored: " + [RestoreProbe]::State($entry.hwnd) }

$first = $saved[0]
[RestoreProbe]::SetForegroundWindow($first.hwnd) | Out-Null
Start-Sleep -Milliseconds 200
"after SetForegroundWindow: " + [RestoreProbe]::State($first.hwnd)
