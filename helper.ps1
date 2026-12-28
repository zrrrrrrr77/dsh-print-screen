param()

# dsh-print-screen 常驻截图助手（唯一的截图实现）。
#
# 启动一次，之后常驻读 stdin；DIB 位图缓冲跨请求复用。
# 冻结窗体及其画笔、字体、画刷在预热后和每次请求后销毁，下次重新创建。
#
# 行协议（ASCII，避免控制台编码问题）：
#   请求：<id>|<hide 0/1>|<delayMs>|<base64(outPath)>[|<base64(processName)>][|<selftest 0/1>]
#   应答：<id>|ok|<matched>|<hideFailed> / <id>|cancel|<matched>|<hideFailed> / <id>|error|<base64(message)>
#   启动完成：ready
#   stdin 关闭或收到 exit：退出
$ErrorActionPreference = 'Stop'

Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
public static class SnapDpi {
  [DllImport("user32.dll")] public static extern bool SetProcessDpiAwarenessContext(IntPtr ctx);
  [DllImport("shcore.dll")] public static extern int SetProcessDpiAwareness(int value);
  [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
  [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);
  [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr hWnd);
  [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
  [DllImport("user32.dll")] public static extern bool IsZoomed(IntPtr hWnd);
  [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr hWnd);
  [DllImport("user32.dll")] public static extern bool IsWindow(IntPtr hWnd);
  [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint lpdwProcessId);
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetWindowText(IntPtr hWnd, System.Text.StringBuilder sb, int max);
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetClassName(IntPtr hWnd, System.Text.StringBuilder sb, int max);
  [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr hWnd, out RECT rect);
  public delegate bool EnumProc(IntPtr hWnd, IntPtr lParam);
  [DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc callback, IntPtr lParam);
  [DllImport("dwmapi.dll")] public static extern int DwmSetWindowAttribute(IntPtr hwnd, int attr, ref int value, int size);
  [DllImport("dwmapi.dll")] public static extern int DwmFlush();
  [DllImport("dwmapi.dll")] public static extern int DwmGetWindowAttribute(IntPtr hwnd, int attr, out RECT rect, int size);
  [DllImport("dwmapi.dll", EntryPoint = "DwmGetWindowAttribute")] public static extern int DwmGetWindowAttributeInt(IntPtr hwnd, int attr, out int value, int size);
  [DllImport("user32.dll")] public static extern bool AttachThreadInput(uint idAttach, uint idAttachTo, bool attach);
  [DllImport("user32.dll")] public static extern bool BringWindowToTop(IntPtr hWnd);
  [DllImport("user32.dll")] public static extern void SwitchToThisWindow(IntPtr hWnd, bool altTab);
  [DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr hWnd, IntPtr insertAfter, int x, int y, int cx, int cy, uint flags);
  [DllImport("user32.dll")] public static extern bool RedrawWindow(IntPtr hWnd, IntPtr rect, IntPtr region, uint flags);
  [DllImport("user32.dll")] public static extern int GetWindowLong(IntPtr hWnd, int index);
  [DllImport("user32.dll")] public static extern int SetWindowLong(IntPtr hWnd, int index, int value);
  [DllImport("user32.dll")] public static extern bool SetLayeredWindowAttributes(IntPtr hWnd, uint colorKey, byte alpha, uint flags);
  [DllImport("kernel32.dll")] public static extern uint GetCurrentThreadId();
  [DllImport("user32.dll", SetLastError = true)] public static extern bool RegisterHotKey(IntPtr hWnd, int id, uint fsModifiers, uint vk);
  [DllImport("user32.dll")] public static extern bool UnregisterHotKey(IntPtr hWnd, int id);
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern bool PeekMessage(IntPtr lpMsg, IntPtr hWnd, uint filterMin, uint filterMax, uint remove);
  [DllImport("user32.dll")] public static extern bool SetWindowDisplayAffinity(IntPtr hWnd, uint dwAffinity);
  public struct RECT { public int Left; public int Top; public int Right; public int Bottom; }
  public struct POINT { public int X; public int Y; }
}
public static class SnapBlit {
  [DllImport("user32.dll")] public static extern IntPtr GetDC(IntPtr hWnd);
  [DllImport("user32.dll")] public static extern int ReleaseDC(IntPtr hWnd, IntPtr hDC);
  [DllImport("gdi32.dll")] public static extern IntPtr CreateCompatibleDC(IntPtr hdc);
  [DllImport("gdi32.dll")] public static extern bool DeleteDC(IntPtr hdc);
  [DllImport("gdi32.dll")] public static extern IntPtr SelectObject(IntPtr hdc, IntPtr obj);
  [DllImport("gdi32.dll")] public static extern bool BitBlt(IntPtr hdcDest, int x, int y, int w, int h, IntPtr hdcSrc, int sx, int sy, int rop);
  [DllImport("gdi32.dll")] public static extern IntPtr CreateDIBSection(IntPtr hdc, ref BITMAPINFO bmi, uint usage, out IntPtr bits, IntPtr hSection, uint offset);
  [DllImport("gdi32.dll")] public static extern bool DeleteObject(IntPtr obj);
  public struct BITMAPINFOHEADER {
    public uint biSize; public int biWidth; public int biHeight;
    public ushort biPlanes; public ushort biBitCount; public uint biCompression;
    public uint biSizeImage; public int biXPelsPerMeter; public int biYPelsPerMeter;
    public uint biClrUsed; public uint biClrImportant;
  }
  public struct BITMAPINFO { public BITMAPINFOHEADER bmiHeader; public uint bmiColors; }
  public const int SRCCOPY = 0x00CC0020;
  public static IntPtr CreateDib(int w, int h, out IntPtr bits) {
    var bmi = new BITMAPINFO();
    bmi.bmiHeader.biSize = (uint)Marshal.SizeOf(typeof(BITMAPINFOHEADER));
    bmi.bmiHeader.biWidth = w;
    bmi.bmiHeader.biHeight = -h;
    bmi.bmiHeader.biPlanes = 1;
    bmi.bmiHeader.biBitCount = 32;
    bmi.bmiHeader.biCompression = 0;
    IntPtr dc = GetDC(IntPtr.Zero);
    IntPtr dib = CreateDIBSection(dc, ref bmi, 0, out bits, IntPtr.Zero, 0);
    ReleaseDC(IntPtr.Zero, dc);
    return dib;
  }
}
"@

$dpiReady = $false
try { $dpiReady = [SnapDpi]::SetProcessDpiAwarenessContext([IntPtr](-4)) } catch { $dpiReady = $false }
if (-not $dpiReady) {
  try { [SnapDpi]::SetProcessDpiAwareness(2) | Out-Null; $dpiReady = $true } catch { $dpiReady = $false }
}
if (-not $dpiReady) {
  try { [SnapDpi]::SetProcessDPIAware() | Out-Null } catch { }
}

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
[System.Windows.Forms.Application]::EnableVisualStyles()

function Write-SnapLog {
  param([string]$Text)
  try {
    $path = Join-Path $env:TEMP 'dsh-print-screen-helper.log'
    $info = Get-Item -LiteralPath $path -ErrorAction SilentlyContinue
    if ($info -ne $null -and $info.Length -gt 262144) { Remove-Item -LiteralPath $path -Force -ErrorAction SilentlyContinue }
    Add-Content -LiteralPath $path -Value ((Get-Date -Format 'yyyy-MM-dd HH:mm:ss') + ' ' + $Text) -Encoding UTF8
  } catch { }
}

# 跨请求复用的状态
$script:snap = @{
  bitmap = $null
  dib = [IntPtr]::Zero
  screenDc = [IntPtr]::Zero
  memDc = [IntPtr]::Zero
  oldObj = [IntPtr]::Zero
  form = $null
  outPath = ''
  saved = $false
  dragging = $false
  firstMove = $false
  ready = $false
  origin = [System.Drawing.Point]::Empty
  rect = [System.Drawing.Rectangle]::Empty
  hidden = @()
  focus = [IntPtr]::Zero
  previousForeground = [IntPtr]::Zero
  restoreFocus = $false
}
$script:ui = $null

# 3C：覆盖层保护是可选开关，默认关闭；用户在启动 DSH 前设置环境变量
# DSH_SCREENSHOT_HIDE_OVERLAYS=1 才会在补抓时尝试临时隐藏已知全屏透明覆盖层。
$script:overlayGuardEnabled = $false
try {
  $script:overlayGuardEnabled = ([Environment]::GetEnvironmentVariable('DSH_SCREENSHOT_HIDE_OVERLAYS') -eq '1')
} catch { }

# Web profile：DSH 页面在浏览器窗口里，识别窗口时要区分已知浏览器进程和其它应用。
$script:browserProcessNames = @('chrome', 'msedge', 'firefox', 'brave', 'vivaldi', 'opera', 'chromium')

function Ensure-Surface {
  $bounds = [System.Windows.Forms.SystemInformation]::VirtualScreen
  if ($null -ne $script:snap.bitmap -and $script:snap.bitmap.Width -eq $bounds.Width -and $script:snap.bitmap.Height -eq $bounds.Height) {
    return $bounds
  }
  if ($null -ne $script:snap.bitmap) { $script:snap.bitmap.Dispose() }
  if ($script:snap.dib -ne [IntPtr]::Zero) {
    [SnapBlit]::SelectObject($script:snap.memDc, $script:snap.oldObj) | Out-Null
    [SnapBlit]::DeleteDC($script:snap.memDc) | Out-Null
    [SnapBlit]::ReleaseDC([IntPtr]::Zero, $script:snap.screenDc) | Out-Null
    [SnapBlit]::DeleteObject($script:snap.dib) | Out-Null
  }
  $bits = [IntPtr]::Zero
  $script:snap.dib = [SnapBlit]::CreateDib($bounds.Width, $bounds.Height, [ref]$bits)
  $script:snap.screenDc = [SnapBlit]::GetDC([IntPtr]::Zero)
  $script:snap.memDc = [SnapBlit]::CreateCompatibleDC($script:snap.screenDc)
  $script:snap.oldObj = [SnapBlit]::SelectObject($script:snap.memDc, $script:snap.dib)
  $script:snap.bitmap = New-Object System.Drawing.Bitmap(
    $bounds.Width,
    $bounds.Height,
    ($bounds.Width * 4),
    [System.Drawing.Imaging.PixelFormat]::Format32bppRgb,
    $bits
  )
  if ($null -ne $script:snap.form) {
    $script:snap.form.Bounds = New-Object System.Drawing.Rectangle($bounds.Left, $bounds.Top, $bounds.Width, $bounds.Height)
  }
  return $bounds
}

# 关闭冻结窗口：直接隐藏。DSH 全程没有被 SW_HIDE，
# 画面一直由它自己保持着，所以隐藏后不会再闪出白色首帧。
# 恢复目标窗口已经改用非激活显示；这里再兜底一次：如果截图前 DSH 不是前台，
# 关闭冻结层之前把前台交还给原来的窗口，避免任何路径把用户从原来的应用里拽出来。
function Close-SnapForm {
  if ($null -eq $script:snap.form) { return }
  $wasVisible = $false
  try { $wasVisible = $script:snap.form.Visible } catch { }
  if ($wasVisible -and -not $script:snap.restoreFocus) {
    $previous = $script:snap.previousForeground
    if ($previous -ne [IntPtr]::Zero) {
      try {
        if ([SnapDpi]::IsWindow($previous)) {
          $fg = [SnapDpi]::GetForegroundWindow()
          $shouldRestore = ($fg -eq [IntPtr]::Zero -or $fg -eq $script:snap.form.Handle)
          if (-not $shouldRestore) {
            foreach ($entry in @($script:snap.hidden)) {
              try { if ([IntPtr]$entry.hwnd -eq $fg) { $shouldRestore = $true; break } } catch { }
            }
          }
          # 用户中途切到别的窗口时不要硬抢回来；只在仍停在冻结层/被还原窗口上时交还。
          if ($shouldRestore) {
            [SnapDpi]::SetForegroundWindow($previous) | Out-Null
          }
        }
      } catch { }
    }
  }
  try { $script:snap.form.Hide() } catch { }
}

# 4A：每次抓屏结束时释放冻结窗体和它专用的 GDI 资源；下一轮由 Ensure-Form
# 懒创建。这样每个窗体每次都经历“首次 Show”，避开部分显卡/DWM 驱动对常驻
# 全屏窗体重定向表面的黑块问题。
function Reset-SnapForm {
  $form = $script:snap.form
  $script:snap.form = $null
  if ($null -ne $form) {
    try { $form.Hide() } catch { }
    try { $form.Dispose() } catch { }
  }
  if ($null -ne $script:ui) {
    foreach ($key in @('edgePen', 'linePen', 'hintFont', 'hintBrush', 'hintShadow')) {
      try {
        $resource = $script:ui[$key]
        if ($null -ne $resource) { $resource.Dispose() }
      } catch { }
    }
    $script:ui = $null
  }
  $script:snap.dragging = $false
  $script:snap.firstMove = $false
  $script:snap.ready = $false
  $script:snap.rect = [System.Drawing.Rectangle]::Empty
}

function Ensure-Form {
  if ($null -ne $script:snap.form) { return $script:snap.form }

  $edgePen = New-Object System.Drawing.Pen([System.Drawing.Color]::FromArgb(200, 0, 0, 0), 1)
  $linePen = New-Object System.Drawing.Pen([System.Drawing.Color]::FromArgb(255, 76, 154, 255), 1)
  $hintFont = New-Object System.Drawing.Font('Microsoft YaHei UI', 11)
  $hintBrush = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::White)
  $hintShadow = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(160, 0, 0, 0))
  $script:ui = @{
    edgePen = $edgePen
    linePen = $linePen
    hintFont = $hintFont
    hintBrush = $hintBrush
    hintShadow = $hintShadow
  }

  $bounds = [System.Windows.Forms.SystemInformation]::VirtualScreen
  $form = New-Object System.Windows.Forms.Form
  $form.AutoScaleMode = [System.Windows.Forms.AutoScaleMode]::None
  $form.FormBorderStyle = [System.Windows.Forms.FormBorderStyle]::None
  $form.StartPosition = [System.Windows.Forms.FormStartPosition]::Manual
  $form.Bounds = New-Object System.Drawing.Rectangle($bounds.Left, $bounds.Top, $bounds.Width, $bounds.Height)
  $form.TopMost = $true
  $form.ShowInTaskbar = $false
  $form.Cursor = [System.Windows.Forms.Cursors]::Cross
  $form.BackColor = [System.Drawing.Color]::Black
  $form.BackgroundImageLayout = [System.Windows.Forms.ImageLayout]::None
  $form.KeyPreview = $true
  $doubleBuffered = [System.Windows.Forms.Control].GetProperty(
    'DoubleBuffered',
    [System.Reflection.BindingFlags]::Instance -bor [System.Reflection.BindingFlags]::NonPublic
  )
  if ($doubleBuffered -ne $null) { $doubleBuffered.SetValue($form, $true) }

  $form.Add_MouseDown({
    param($sender, $eventArgs)
    # 冻结层刚盖上来、画面还在换（先 A 帧后 B 帧）时不接受拖框，
    # 否则可能框到一帧正在被重写的位图。
    if (-not $script:snap.ready) { return }
    if ($eventArgs.Button -ne [System.Windows.Forms.MouseButtons]::Left) {
      Close-SnapForm
      return
    }
    $script:snap.dragging = $true
    $script:snap.firstMove = $true
    $script:snap.origin = $eventArgs.Location
    $script:snap.rect = New-Object System.Drawing.Rectangle($eventArgs.X, $eventArgs.Y, 0, 0)
    $script:snap.form.Invalidate()
  })

  $form.Add_MouseMove({
    param($sender, $eventArgs)
    if (-not $script:snap.dragging) { return }
    $oldRect = $script:snap.rect
    $left = [Math]::Min($script:snap.origin.X, $eventArgs.X)
    $top = [Math]::Min($script:snap.origin.Y, $eventArgs.Y)
    $right = [Math]::Max($script:snap.origin.X, $eventArgs.X)
    $bottom = [Math]::Max($script:snap.origin.Y, $eventArgs.Y)
    $script:snap.rect = [System.Drawing.Rectangle]::FromLTRB($left, $top, $right, $bottom)
    if ($script:snap.firstMove) {
      $script:snap.firstMove = $false
      $script:snap.form.Invalidate()
    } else {
      $dirty = [System.Drawing.Rectangle]::Union($oldRect, $script:snap.rect)
      $dirty.Inflate(12, 40)
      $script:snap.form.Invalidate($dirty)
    }
  })

  $form.Add_MouseUp({
    param($sender, $eventArgs)
    if (-not $script:snap.ready) { return }
    if (-not $script:snap.dragging) { return }
    $script:snap.dragging = $false
    $rect = $script:snap.rect
    if ($rect.Width -ge 4 -and $rect.Height -ge 4) {
      $bitmap = $script:snap.bitmap
      $safeLeft = [Math]::Max(0, [Math]::Min($rect.Left, $bitmap.Width - 1))
      $safeTop = [Math]::Max(0, [Math]::Min($rect.Top, $bitmap.Height - 1))
      $safeRight = [Math]::Max($safeLeft + 1, [Math]::Min($rect.Right, $bitmap.Width))
      $safeBottom = [Math]::Max($safeTop + 1, [Math]::Min($rect.Bottom, $bitmap.Height))
      $cropRect = New-Object System.Drawing.Rectangle($safeLeft, $safeTop, ($safeRight - $safeLeft), ($safeBottom - $safeTop))
      $crop = $bitmap.Clone($cropRect, $bitmap.PixelFormat)
      try {
        $crop.Save($script:snap.outPath, [System.Drawing.Imaging.ImageFormat]::Png)
        $script:snap.saved = $true
      } finally {
        $crop.Dispose()
      }
    }
    Close-SnapForm
  })

  $form.Add_KeyDown({
    param($sender, $eventArgs)
    if ($eventArgs.KeyCode -eq [System.Windows.Forms.Keys]::Escape) {
      Close-SnapForm
    }
  })

  $form.Add_Paint({
    param($sender, $eventArgs)
    if (-not $script:snap.painted) {
      $script:snap.painted = $true
      Write-SnapLog ("first paint {0}ms after show" -f [int]((Get-Date) - $script:snap.shownAt).TotalMilliseconds)
    }
    $g = $eventArgs.Graphics
    # 关闭时整屏刷黑（盖住 DSH 的首帧白色），其余时候贴冻结画面。
    # 用 GDI 的 BitBlt 把冻结画面直接贴到窗口 DC 上：比 WinForms 画 BackgroundImage
    # 快一个数量级（整屏 7680×2160 的 BackgroundImage 首次绘制要 ~500ms）
    $clip = $eventArgs.ClipRectangle
    if ($clip.Width -gt 0 -and $clip.Height -gt 0 -and $script:snap.memDc -ne [IntPtr]::Zero) {
      $hdc = $g.GetHdc()
      try {
        [SnapBlit]::BitBlt(
          $hdc, $clip.X, $clip.Y, $clip.Width, $clip.Height,
          $script:snap.memDc, $clip.X, $clip.Y, [SnapBlit]::SRCCOPY
        ) | Out-Null
      } finally {
        $g.ReleaseHdc($hdc)
      }
    }
    $r = $script:snap.rect
    if ($script:snap.dragging -and $r.Width -gt 1 -and $r.Height -gt 1) {
      $g.DrawRectangle($script:ui.edgePen, $r.Left, $r.Top, [Math]::Max(1, $r.Width - 1), [Math]::Max(1, $r.Height - 1))
      if ($r.Width -ge 4 -and $r.Height -ge 4) {
        $g.DrawRectangle($script:ui.linePen, ($r.Left + 1), ($r.Top + 1), [Math]::Max(1, $r.Width - 3), [Math]::Max(1, $r.Height - 3))
      }
      $text = "$($r.Width) × $($r.Height)"
      if ($r.Top -ge 32) { $textY = $r.Top - 28 } else { $textY = $r.Bottom + 6 }
      $g.DrawString($text, $script:ui.hintFont, $script:ui.hintShadow, ($r.Left + 1), ($textY + 1))
      $g.DrawString($text, $script:ui.hintFont, $script:ui.hintBrush, $r.Left, $textY)
    }
    $hint = '拖动框选区域 · Esc 取消'
    $g.DrawString($hint, $script:ui.hintFont, $script:ui.hintShadow, 41, 25)
    $g.DrawString($hint, $script:ui.hintFont, $script:ui.hintBrush, 40, 24)
  })

  $script:snap.form = $form
  return $form
}

# Web profile：DSH 页面标题通常是 “<会话标题> — DeepSeek Harness”（注意分隔符是
# U+2014 破折号，不是普通连字符），浏览器再追加 “ - Google Chrome” 等后缀。只对已知
# 浏览器进程的窗口使用这条规则，避免标题里碰巧出现这几个字的其它应用被误隐藏。
# Edge 的标题可能在浏览器名之前带个人资料名。
function Test-BrowserDshTitle {
  param([string]$Title, [string]$ProcessName)
  if ([string]::IsNullOrWhiteSpace($Title) -or [string]::IsNullOrWhiteSpace($ProcessName)) { return $false }
  # Edge v115+ 的系统窗口标题在 Microsoft 与 Edge 之间插入 U+200B 零宽空格；
  # 先去掉零宽字符，否则 "Microsoft​Edge" 永远匹配不上。
  $titleTrimmed = [regex]::Replace($Title, '[\u200B\u200C\u200D\uFEFF]', '').TrimEnd()
  $patterns = @{
    chrome = '^(?:.*\s+[—–-]\s+)?DeepSeek Harness - Google Chrome(?: - .+)?$'
    # Edge 的真实标题：
    #   单标签  <页面标题> - <资料名> - Microsoft​Edge
    #   多标签  <页面标题> and N more page(s) - <资料名> - Microsoft​Edge
    #   中文    <页面标题> 和另外 N 个页面 - <资料名> - Microsoft Edge
    # 资料名可以含 " - "，所以 DSH 之后允许多段；多标签后缀只认明确格式，
    # 避免把 "DeepSeek Harness 文档 - ..." 这类普通网页标题误判成 DSH。
    msedge = '^(?:.*\s+[—–-]\s+)?DeepSeek Harness(?:\s+and\s+\d+\s+more\s+pages?|\s*和另外\s*\d+\s*个\s*(?:页面|标签页))?(?: - .+)? - Microsoft\s*Edge(?: - .+)?$'
    firefox = '^(?:.*\s+[—–-]\s+)?DeepSeek Harness - Mozilla Firefox(?: Private Browsing)?(?: - .+)?$'
    brave = '^(?:.*\s+[—–-]\s+)?DeepSeek Harness - Brave(?: - .+)?$'
    vivaldi = '^(?:.*\s+[—–-]\s+)?DeepSeek Harness - Vivaldi(?: - .+)?$'
    opera = '^(?:.*\s+[—–-]\s+)?DeepSeek Harness - Opera(?: GX)?(?: - .+)?$'
    chromium = '^(?:.*\s+[—–-]\s+)?DeepSeek Harness - Chromium(?: - .+)?$'
  }
  $processKey = $ProcessName.ToLowerInvariant()
  if (-not $patterns.ContainsKey($processKey)) { return $false }
  return [System.Text.RegularExpressions.Regex]::IsMatch(
    $titleTrimmed,
    $patterns[$processKey],
    [System.Text.RegularExpressions.RegexOptions]::IgnoreCase
  )
}

function Get-TargetWindows {
  param([string]$OnlyProcess, $Into)
  $pids = New-Object System.Collections.ArrayList
  foreach ($proc in @(Get-Process -Name $OnlyProcess -ErrorAction SilentlyContinue)) {
    if ($null -ne $proc) { [void]$pids.Add([uint32]$proc.Id) }
  }
  # 只有默认目标 “DeepSeek Harness” 才启用浏览器规则；自定义进程名仍沿用旧语义，
  # 避免把整个进程族的所有窗口都当成浏览器里的 DSH 标签页。
  $browserPids = @{}
  if ($OnlyProcess -ieq 'DeepSeek Harness') {
    foreach ($proc in @(Get-Process -Name $script:browserProcessNames -ErrorAction SilentlyContinue)) {
      if ($null -ne $proc) { $browserPids[[uint32]$proc.Id] = $proc.ProcessName }
    }
  }
  $callback = [SnapDpi+EnumProc]{
    param($hWnd, $lParam)
    if (-not [SnapDpi]::IsWindowVisible($hWnd)) { return $true }
    # 其它虚拟桌面上的窗口仍 IsWindowVisible，但会被 DWM cloak；最小化窗口不会被
    # cloak（已实测），所以这里不影响最小化 DSH 的匹配。
    $cloaked = 0
    try {
      if ([SnapDpi]::DwmGetWindowAttributeInt($hWnd, 14, [ref]$cloaked, 4) -eq 0 -and $cloaked -ne 0) { return $true }
    } catch { }
    $windowPid = 0
    [SnapDpi]::GetWindowThreadProcessId($hWnd, [ref]$windowPid) | Out-Null
    $buffer = New-Object System.Text.StringBuilder 512
    [void][SnapDpi]::GetWindowText($hWnd, $buffer, 512)
    $title = $buffer.ToString()
    $isBrowser = $browserPids.ContainsKey([uint32]$windowPid)
    $matched = $pids -contains $windowPid
    if (-not $matched) {
      # 桌面版 DSH 窗口标题以 “DeepSeek Harness” 结尾；宿主进程名未必叫这个，所以标题也算一条线索。
      $titleEnds = $title.TrimEnd().EndsWith($OnlyProcess, [System.StringComparison]::OrdinalIgnoreCase)
      if ($isBrowser) {
        # Chrome/Edge 等会把标题变成 “... - DeepSeek Harness - Google Chrome”，EndsWith 不再成立。
        $matched = $titleEnds -or (Test-BrowserDshTitle -Title $title -ProcessName ([string]$browserPids[[uint32]$windowPid]))
      } else {
        # 资源管理器里一个恰好叫 “DeepSeek Harness” 的文件夹，标题也会以它结尾；
        # 只排除资源管理器窗口类，避免把同名文件夹当成 DSH 窗口。
        if ($titleEnds) {
          $classBuffer = New-Object System.Text.StringBuilder 256
          [void][SnapDpi]::GetClassName($hWnd, $classBuffer, 256)
          $className = $classBuffer.ToString()
          if ($className -eq 'CabinetWClass' -or $className -eq 'ExploreWClass') { $titleEnds = $false }
        }
        $matched = $titleEnds
      }
    }
    if ($matched) { [void]$Into.Add(@{ hwnd = $hWnd; title = $title; browser = $isBrowser }) }
    return $true
  }
  [SnapDpi]::EnumWindows($callback, [IntPtr]::Zero) | Out-Null
  Write-SnapLog ("target {0}: pids={1} browserPids={2} matched={3}" -f $OnlyProcess, $pids.Count, $browserPids.Count, $Into.Count)
  return $Into.Count
}

function Hide-TargetWindows {
  param($Targets, $Into, $Failed)
  foreach ($target in $Targets) {
    $style = 0
    try { $style = [SnapDpi]::GetWindowLong($target.hwnd, -20) } catch { $style = 0 }
    $zoomed = $false
    try { $zoomed = [SnapDpi]::IsZoomed($target.hwnd) } catch { }
    $applied = $false
    $fallback = $false
    $failed = $false
    $gone = $false
    if ($target.browser) {
      # ShowWindow 的返回值不是成功标志；必须读回真实窗口状态。
      try { [SnapDpi]::ShowWindow($target.hwnd, 0) | Out-Null } catch { }
      try {
        if (-not [SnapDpi]::IsWindow($target.hwnd)) { $gone = $true }
        elseif (-not [SnapDpi]::IsWindowVisible($target.hwnd)) { $fallback = $true }
        else { $failed = $true }
      } catch { $failed = $true }
    } else {
      # 桌面版 Electron：优先 alpha=0，失败才退回 SW_HIDE。
      try {
        [SnapDpi]::SetWindowLong($target.hwnd, -20, ($style -bor 0x80000)) | Out-Null
        $applied = [SnapDpi]::SetLayeredWindowAttributes($target.hwnd, 0, 0, 0x2)
      } catch { $applied = $false }
      if (-not $applied) {
        # 分层样式可能已经写进去了；退回 SW_HIDE 前必须把旧样式还原。
        # 否则 fallback 还原只负责 ShowWindow，WS_EX_LAYERED 会留在 DSH 窗口上。
        try { [SnapDpi]::SetWindowLong($target.hwnd, -20, [int]$style) | Out-Null } catch { }
        try { [SnapDpi]::ShowWindow($target.hwnd, 0) | Out-Null } catch { }
        try {
          if (-not [SnapDpi]::IsWindow($target.hwnd)) { $gone = $true }
          elseif (-not [SnapDpi]::IsWindowVisible($target.hwnd)) { $fallback = $true }
          else { $failed = $true }
        } catch { $failed = $true }
      }
    }
    # 枚举后窗口可能已被用户关闭：不需要恢复，也不算隐藏失败。
    if ($gone) { continue }
    if ($applied -or $fallback) {
      [void]$Into.Add(@{
        hwnd = $target.hwnd
        title = $target.title
        style = $style
        ret = $applied
        fallback = $fallback
        zoomed = $zoomed
      })
      continue
    }
    if ($failed) {
      # 分层样式可能已经写入但 alpha 设置失败，先尽量还原再按用户选择继续截图。
      if (-not $target.browser) {
        try { [SnapDpi]::SetWindowLong($target.hwnd, -20, [int]$style) | Out-Null } catch { }
      }
      if ($null -ne $Failed) { [void]$Failed.Add($target) }
      Write-SnapLog ("hide failed: len={0} browser={1}" -f $target.title.Length, $target.browser)
    }
  }
}

# 冻结层「对用户可见、对截图不可见」：WDA_EXCLUDEFROMCAPTURE（Win10 2004+）。
# 有了它才能先把冻结层盖到屏幕上、再隐藏 DSH —— 用户看不到 DSH 消失那一下。
function Enable-CaptureExclusion {
  param($Form)
  try {
    if ([Environment]::OSVersion.Version.Build -lt 19041) { return $false }
    $null = $Form.Handle    # 取一次句柄，确保窗口对象已经建出来
    return [SnapDpi]::SetWindowDisplayAffinity($Form.Handle, 0x11)
  } catch {
    return $false
  }
}

function Restore-TargetWindows {
  param($Hidden, $Focus, [switch]$RestoreFocus)
  $focusHwnd = [IntPtr]::Zero
  if ($null -ne $Focus) {
    try { $focusHwnd = [IntPtr]$Focus } catch { $focusHwnd = [IntPtr]::Zero }
  }
  $restored = 0
  $failures = 0
  foreach ($entry in $Hidden) {
    $handle = [IntPtr]::Zero
    try { $handle = [IntPtr]$entry.hwnd } catch { $handle = [IntPtr]::Zero }
    if ($handle -eq [IntPtr]::Zero) { continue }
    try {
      if (-not [SnapDpi]::IsWindow($handle)) { continue }
      if ($entry.fallback) {
        # SWP_SHOWWINDOW 只把隐藏窗口显示出来，不改变最大化/最小化状态，也不会激活它；
        # 用非激活方式恢复，避免从别的应用按热键时把 DSH 抢到前台或顶到最上层。
        [SnapDpi]::SetWindowPos($handle, [IntPtr]::Zero, 0, 0, 0, 0, 0x0057) | Out-Null
      } else {
        # 恢复不透明并去掉分层样式（窗口从未被隐藏，画面不用重绘）
        $originalLayered = (([int]$entry.style -band 0x80000) -ne 0)
        $alphaRestored = $false
        try { $alphaRestored = [SnapDpi]::SetLayeredWindowAttributes($handle, 0, 255, 0x2) } catch { $alphaRestored = $false }
        try { [SnapDpi]::SetWindowLong($handle, -20, [int]$entry.style) | Out-Null } catch { }
        if (-not [SnapDpi]::IsWindow($handle)) { continue }
        $layeredNow = (([SnapDpi]::GetWindowLong($handle, -20) -band 0x80000) -ne 0)
        if ($layeredNow -ne $originalLayered) {
          throw "layered style restore mismatch hwnd=$handle"
        }
        if ($layeredNow -and -not $alphaRestored) {
          throw "layered window opacity restore failed hwnd=$handle"
        }
      }
      # 需要还焦点时，下面的焦点恢复逻辑会显式 BringWindowToTop/SetForegroundWindow；
      # 不需要时这里不再无条件 HWND_TOP，避免把后台的 DSH 顶到用户窗口上面。
      if ($entry.fallback -and -not [SnapDpi]::IsWindowVisible($handle)) {
        throw "window restore left hwnd=$handle invisible"
      }
      $restored++
    } catch {
      $failures++
      Write-SnapLog ("restore window failed hwnd={0}: {1}" -f $handle, $_.Exception.Message)
    }
  }
  if ($focusHwnd -eq [IntPtr]::Zero -and $Hidden.Count -gt 0) {
    try { $focusHwnd = [IntPtr]$Hidden[0].hwnd } catch { $focusHwnd = [IntPtr]::Zero }
  }
  if ($focusHwnd -ne [IntPtr]::Zero) {
    try { if (-not [SnapDpi]::IsWindow($focusHwnd)) { $focusHwnd = [IntPtr]::Zero } } catch { }
  }
  if ($failures -eq 0 -and $RestoreFocus -and $focusHwnd -ne [IntPtr]::Zero) {
    # 还原后把主窗口抢回前台：不这样做窗口会留在别的窗口后面
    $foreground = [SnapDpi]::GetForegroundWindow()
    if ($foreground -ne $focusHwnd) {
      $foregroundPid = 0
      $foregroundThread = [SnapDpi]::GetWindowThreadProcessId($foreground, [ref]$foregroundPid)
      $myThread = [SnapDpi]::GetCurrentThreadId()
      $attached = $false
      try {
        if ($foregroundThread -ne 0 -and $foregroundThread -ne $myThread) {
          $attached = [SnapDpi]::AttachThreadInput($myThread, $foregroundThread, $true)
        }
        [SnapDpi]::BringWindowToTop($focusHwnd) | Out-Null
        [SnapDpi]::SwitchToThisWindow($focusHwnd, $false)
        [SnapDpi]::SetForegroundWindow($focusHwnd) | Out-Null
      } finally {
        if ($attached) { [SnapDpi]::AttachThreadInput($myThread, $foregroundThread, $false) | Out-Null }
      }
    }
    Write-SnapLog ("restore focus hwnd={0} fgBefore={1} fgAfter={2}" -f $focusHwnd, $foreground, [SnapDpi]::GetForegroundWindow())
  }
  if ($failures -gt 0) { throw ("failed to restore {0} target window(s)" -f $failures) }
  return $restored
}

# 3C：可选的全屏透明覆盖层保护。默认关闭，只有 DSH_SCREENSHOT_HIDE_OVERLAYS=1 才启用。
# 只匹配两类已知窗口类名，并要求它至少覆盖某一块显示屏的一半面积；抓完立即恢复。
function Get-OverlayGuardTargets {
  $found = New-Object System.Collections.ArrayList
  $callback = [SnapDpi+EnumProc]{
    param($hWnd, $lParam)
    try {
      if (-not [SnapDpi]::IsWindowVisible($hWnd)) { return $true }
      # 其他虚拟桌面或被系统 cloaked 的窗口不参与当前抓屏，不应被隐藏。
      $cloaked = 0
      if ([SnapDpi]::DwmGetWindowAttributeInt($hWnd, 14, [ref]$cloaked, 4) -eq 0 -and $cloaked -ne 0) { return $true }
      $buffer = New-Object System.Text.StringBuilder 256
      [void][SnapDpi]::GetClassName($hWnd, $buffer, 256)
      $className = $buffer.ToString()
      if ($className -ne 'CEF-OSC-WIDGET' -and $className -ne 'Windows.UI.Core.CoreWindow') { return $true }
      $rect = [SnapDpi+RECT]::new()
      if (-not [SnapDpi]::GetWindowRect($hWnd, [ref]$rect)) { return $true }
      $w = [int]($rect.Right - $rect.Left)
      $h = [int]($rect.Bottom - $rect.Top)
      if ($w -le 0 -or $h -le 0) { return $true }
      $fullscreen = $false
      foreach ($screen in [System.Windows.Forms.Screen]::AllScreens) {
        $sb = $screen.Bounds
        $left = [Math]::Max([int]$rect.Left, [int]$sb.Left)
        $top = [Math]::Max([int]$rect.Top, [int]$sb.Top)
        $right = [Math]::Min([int]$rect.Right, [int]$sb.Right)
        $bottom = [Math]::Min([int]$rect.Bottom, [int]$sb.Bottom)
        $iw = [Math]::Max(0, $right - $left)
        $ih = [Math]::Max(0, $bottom - $top)
        $covered = [int64]$iw * [int64]$ih
        $screenArea = [int64]$sb.Width * [int64]$sb.Height
        if ($screenArea -gt 0 -and ($covered * 2) -ge $screenArea) { $fullscreen = $true; break }
      }
      if ($fullscreen) { [void]$found.Add(@{ hwnd = $hWnd; className = $className }) }
    } catch { }
    return $true
  }
  [SnapDpi]::EnumWindows($callback, [IntPtr]::Zero) | Out-Null
  return $found
}

function Hide-CaptureOverlays {
  $held = New-Object System.Collections.ArrayList
  foreach ($overlay in @(Get-OverlayGuardTargets)) {
    $hwnd = [IntPtr]$overlay.hwnd
    try {
      [SnapDpi]::ShowWindow($hwnd, 0) | Out-Null
      if ([SnapDpi]::IsWindow($hwnd) -and -not [SnapDpi]::IsWindowVisible($hwnd)) {
        [void]$held.Add($overlay)
      } elseif ([SnapDpi]::IsWindow($hwnd)) {
        Write-SnapLog ("overlay guard hide failed hwnd={0}" -f $hwnd)
      }
    } catch {
      Write-SnapLog ("overlay guard hide error hwnd={0}: {1}" -f $hwnd, $_.Exception.Message)
    }
  }
  if ($held.Count -gt 0) {
    try { [SnapDpi]::DwmFlush() | Out-Null } catch { }
    Start-Sleep -Milliseconds 16
  }
  Write-SnapLog ("overlay guard hidden={0}" -f $held.Count)
  return $held
}

function Restore-CaptureOverlays {
  param($Held)
  $failed = 0
  foreach ($overlay in @($Held)) {
    $hwnd = [IntPtr]$overlay.hwnd
    try {
      if (-not [SnapDpi]::IsWindow($hwnd)) { continue }
      # 同样用非激活显示，保留覆盖层自己的最大化/最小化状态，也不抢前台。
      [SnapDpi]::SetWindowPos($hwnd, [IntPtr]::Zero, 0, 0, 0, 0, 0x0057) | Out-Null
      if (-not [SnapDpi]::IsWindowVisible($hwnd)) {
        try { [SnapDpi]::DwmFlush() | Out-Null } catch { }
        [SnapDpi]::SetWindowPos($hwnd, [IntPtr]::Zero, 0, 0, 0, 0, 0x0057) | Out-Null
      }
      if (-not [SnapDpi]::IsWindowVisible($hwnd)) {
        $failed++
        Write-SnapLog ("overlay guard restore failed hwnd={0}" -f $hwnd)
      }
    } catch {
      $failed++
      Write-SnapLog ("overlay guard restore error hwnd={0}: {1}" -f $hwnd, $_.Exception.Message)
    }
  }
  try { [SnapDpi]::DwmFlush() | Out-Null } catch { }
  if ($failed -gt 0) { Write-SnapLog ("overlay guard restore failed={0}" -f $failed) }
}

# 当前前台窗口标题，写日志用
function Get-ForegroundTitle {
  try {
    $handle = [SnapDpi]::GetForegroundWindow()
    if ($handle -eq [IntPtr]::Zero) { return '(none)' }
    $buffer = New-Object System.Text.StringBuilder 512
    [void][SnapDpi]::GetWindowText($handle, $buffer, 512)
    return $buffer.ToString()
  } catch {
    return '(unknown)'
  }
}

function Copy-ScreenToBuffer {
  $bounds = Ensure-Surface
  $ok = $false
  foreach ($screen in [System.Windows.Forms.Screen]::AllScreens) {
    $b = $screen.Bounds
    $ok = [SnapBlit]::BitBlt(
      $script:snap.memDc, ($b.X - $bounds.Left), ($b.Y - $bounds.Top), $b.Width, $b.Height,
      $script:snap.screenDc, $b.X, $b.Y, [SnapBlit]::SRCCOPY
    ) -or $ok
  }
  if (-not $ok) {
    # 兜底：GDI+ 逐屏拷贝
    $graphics = [System.Drawing.Graphics]::FromImage($script:snap.bitmap)
    try {
      foreach ($screen in [System.Windows.Forms.Screen]::AllScreens) {
        $b = $screen.Bounds
        $graphics.CopyFromScreen($b.X, $b.Y, ($b.X - $bounds.Left), ($b.Y - $bounds.Top), $b.Size)
      }
    } finally {
      $graphics.Dispose()
    }
  }
  return $bounds
}

# 冻结层已经盖住屏幕之后，只需要把「被隐藏窗口占的那几块」重抓一遍，
# 代替整屏重抓（整屏 7680×2150 要 70~145ms，一块窗口通常 3~10ms）。
# 返回重抓了几块，并把对应区域标记为需要重绘。
function Update-CaptureRects {
  param($Hidden, $Bounds)
  $patched = 0
  if ($null -eq $script:snap.form -or $script:snap.memDc -eq [IntPtr]::Zero) { return 0 }
  foreach ($entry in $Hidden) {
    try {
      $rect = [SnapDpi+RECT]::new()
      [SnapDpi]::GetWindowRect([IntPtr]$entry.hwnd, [ref]$rect) | Out-Null
      $w = [int]($rect.Right - $rect.Left)
      $h = [int]($rect.Bottom - $rect.Top)
      if ($w -le 0 -or $h -le 0) { continue }
      # 外扩 24px：DWM 窗口阴影画在窗口矩形外面，不一起重抓会留下一圈鬼影
      $pad = 24
      # 可见窗口矩形（DWM 扩展边框）：最大化窗口的可见范围到工作区为止，
      # 不含 GetWindowRect 多出来的那圈不可见边框，用它判断有没有真的盖住任务栏。
      $vis = [SnapDpi+RECT]::new()
      $dwmOk = $false
      try { $dwmOk = ([SnapDpi]::DwmGetWindowAttribute([IntPtr]$entry.hwnd, 9, [ref]$vis, 16) -eq 0) } catch { $dwmOk = $false }
      if (-not $dwmOk) {
        $vis = $rect
        # DWM 取不到时，最大化窗口的 GetWindowRect 含不可见边框，按工作区算
        try { if ([SnapDpi]::IsZoomed([IntPtr]$entry.hwnd)) { $vis.Bottom = $vis.Top; } } catch { }
      }
      $left = [int]$rect.Left - $pad
      $top = [int]$rect.Top - $pad
      $right = [int]$rect.Right + $pad
      $bottom = [int]$rect.Bottom + $pad
      # 任务栏（时钟/天气块）在窗口下方，隐藏窗口时它会重绘；把它排进补抓范围，
      # 读到的就是重绘中的半帧（日期行出现重影）。补抓按显示器逐一裁剪，每块屏
      # 取它的 WorkingArea（天然不含任务栏）；跨屏窗口在每块屏上各补一块，
      # 不会被裁到只剩一块屏。只有可见窗口真的盖住该屏任务栏（全屏窗口）时才放开。
      foreach ($screen in [System.Windows.Forms.Screen]::AllScreens) {
        try {
          $sb = $screen.Bounds
          $area = $screen.WorkingArea
          # 只看可见窗口在「这块屏上」的那部分有没有越出工作区；
          # 窗口在别的屏上时不参与这一块屏的判断，否则会误判成盖住任务栏。
          $vcl = [Math]::Max([int]$vis.Left, [int]$sb.Left)
          $vct = [Math]::Max([int]$vis.Top, [int]$sb.Top)
          $vcr = [Math]::Min([int]$vis.Right, [int]$sb.Right)
          $vcb = [Math]::Min([int]$vis.Bottom, [int]$sb.Bottom)
          $coversTaskbar = $false
          if ($vcr -gt $vcl -and $vcb -gt $vct) {
            $coversTaskbar = ($vcr -gt $area.Right) -or ($vcb -gt $area.Bottom) -or ($vcl -lt $area.Left) -or ($vct -lt $area.Top)
          }
          $limit = $area
          if ($coversTaskbar) { $limit = $sb }
          $cl = [Math]::Max($left, [Math]::Max($limit.Left, $Bounds.Left))
          $ct = [Math]::Max($top, [Math]::Max($limit.Top, $Bounds.Top))
          $cr = [Math]::Min($right, [Math]::Min($limit.Right, $Bounds.Right))
          $cb = [Math]::Min($bottom, [Math]::Min($limit.Bottom, $Bounds.Bottom))
          $cw = $cr - $cl
          $ch = $cb - $ct
          if ($cw -le 0 -or $ch -le 0) { continue }
          $ok = [SnapBlit]::BitBlt(
            $script:snap.memDc, ($cl - $Bounds.Left), ($ct - $Bounds.Top), $cw, $ch,
            $script:snap.screenDc, $cl, $ct, [SnapBlit]::SRCCOPY
          )
          if ($ok) {
            $patched++
            $script:snap.form.Invalidate((New-Object System.Drawing.Rectangle(($cl - $Bounds.Left), ($ct - $Bounds.Top), $cw, $ch)))
          }
        } catch { }
      }
    } catch { }
  }
  return $patched
}
function Invoke-CaptureCore {
  param(
    [Parameter(Mandatory = $true)][string]$OutPath,
    [bool]$Hide = $true,
    [int]$DelayMs = 30,
    [string]$OnlyProcess = 'DeepSeek Harness',
    [bool]$SelfTest = $false
  )

  $script:snap.saved = $false
  $script:snap.outPath = $OutPath
  $script:snap.dragging = $false
  $script:snap.firstMove = $false
  $script:snap.ready = $false
  $script:snap.rect = [System.Drawing.Rectangle]::Empty

  $hidden = New-Object System.Collections.ArrayList
  $focus = [IntPtr]::Zero
  $matched = $null
  # 隐藏之前谁在前台。只有 DSH 本来就是前台窗口时，还原后才把它提回前台；
  # 从浏览器/行情软件按全局热键截图时抢焦点会把用户从正在看的窗口里拽出来。
  $foregroundBefore = [SnapDpi]::GetForegroundWindow()
  $restoreFocus = $false
  $script:snap.previousForeground = $foregroundBefore
  $script:snap.restoreFocus = $false
  $script:snap.hidden = @()
  $hideFailed = New-Object System.Collections.ArrayList
  $windowsRestored = $false

  # 从第一次隐藏尝试起就进入恢复保护：多目标场景中，即使后续目标处理异常，
  # 前面已经隐藏的窗口也必须在 catch 中恢复。
  try {
  # 先抓一帧（这时 DSH 还看得见），把冻结层盖上去。冻结层对截图不可见
  # （WDA_EXCLUDEFROMCAPTURE），所以接下来可以放心隐藏 DSH、再重抓一帧干净的。
  # 原来是「先隐藏 → 等 60ms → 抓屏 70ms → 冻结层首帧 30ms」，这一百多毫秒里
  # DSH 的位置会露出后面的桌面，看起来就是 DSH 闪了一下。
  $form = Ensure-Form
  $preCovered = $false
  if ($Hide -and -not $SelfTest -and (Enable-CaptureExclusion -Form $form)) {
    try {
    $coverWatch = [System.Diagnostics.Stopwatch]::StartNew()
    $coverBounds = Copy-ScreenToBuffer
    $coverCaptureMs = $coverWatch.ElapsedMilliseconds
    $form.Bounds = New-Object System.Drawing.Rectangle($coverBounds.Left, $coverBounds.Top, $coverBounds.Width, $coverBounds.Height)
    $script:snap.painted = $false
    $script:snap.shownAt = Get-Date
    $form.Show()
    $form.Activate()
    # 立刻同步画一帧：窗口先合成出黑底、再等 40ms 才画，就会闪一下黑。
    # Refresh() 把 Paint 拉到这次合成之前，窗口一出现就已经是冻结画面。
    $form.Refresh()
    [System.Windows.Forms.Application]::DoEvents()
    $coverDeadline = [DateTime]::Now.AddMilliseconds(400)
    while (-not $script:snap.painted -and [DateTime]::Now -lt $coverDeadline) {
      [System.Windows.Forms.Application]::DoEvents()
      Start-Sleep -Milliseconds 2
    }
    $coverWatch.Stop()
    Write-SnapLog ("cover {0}ms (frameA={1}ms) painted={2}" -f $coverWatch.ElapsedMilliseconds, $coverCaptureMs, $script:snap.painted)
    $preCovered = $true
    } catch {
      # 覆盖阶段出任何问题都不能把屏幕留在冻结层上；该窗体已经 Show 过，
      # 后续降级路径也必须换一个新窗体，避免复用可能异常的 DWM 表面。
      Write-SnapLog ("cover failed: " + $_.Exception.Message)
      try { Reset-SnapForm } catch { }
      $preCovered = $false
    }
  }

  if ($Hide) {
    $targets = New-Object System.Collections.ArrayList
    $matched = Get-TargetWindows -OnlyProcess $OnlyProcess -Into $targets
    Hide-TargetWindows -Targets $targets -Into $hidden -Failed $hideFailed
    $script:snap.hidden = $hidden
    # 还原后要把主窗口抢回前台，否则它会留在其它窗口后面（任务栏看得见、点一下才回来）。
    # 匹配到的可能不止一个窗口（弹出层、提示框），挑面积最大的那个当主窗口。
    if ($hidden.Count -gt 0) {
      $bestArea = 0
      foreach ($entry in $hidden) {
        try {
          $rect = [SnapDpi+RECT]::new()
          [SnapDpi]::GetWindowRect([IntPtr]$entry.hwnd, [ref]$rect) | Out-Null
          $area = ([int64]($rect.Right - $rect.Left)) * ([int64]($rect.Bottom - $rect.Top))
          if ($area -gt $bestArea) { $bestArea = $area; $focus = [IntPtr]$entry.hwnd }
        } catch { }
      }
      if ($focus -eq [IntPtr]::Zero) {
        try { $focus = [IntPtr]$hidden[0].hwnd } catch { $focus = [IntPtr]::Zero }
      }
      # 前台窗口是这批被隐藏的窗口之一（通常是主窗口，也可能是弹出层）才还焦点
      foreach ($entry in $hidden) {
        try { if ([IntPtr]$entry.hwnd -eq $foregroundBefore) { $restoreFocus = $true } } catch { }
      }
      $script:snap.restoreFocus = $restoreFocus
      if ($restoreFocus -and $foregroundBefore -ne [IntPtr]::Zero) {
        # 原本在前台的可能是较小的 DSH 窗口或对话框；还焦点时优先还给它。
        $focus = $foregroundBefore
      }
    }
    if ($hidden.Count -gt 0) {
      # 只记标题长度，不记标题本身：标题常含会话名、文件名、网页标题，属于隐私
      $detail = ($hidden | ForEach-Object { "len={0}[alpha={1},fallback={2}]" -f $_.title.Length, $_.ret, $_.fallback }) -join ' || '
      Write-SnapLog ("hide {0}: {1}" -f $hidden.Count, $detail)
      # 过渡动画关不掉时退回长一点的等待，避免抓到渐隐残影
      $settle = 60
      if (@($hidden | Where-Object { $_.fallback }).Count -gt 0) { $settle = 200 }
      if ($preCovered -and $settle -lt 200) {
        # 屏幕已经被冻结层盖住，这里只为等 DWM 把「DSH 已隐藏」合成出来
        try { [SnapDpi]::DwmFlush() | Out-Null } catch { }
        $settle = 8
      }
      Start-Sleep -Milliseconds $settle
    } elseif ($DelayMs -gt 0) { Start-Sleep -Milliseconds $DelayMs }
  } elseif ($DelayMs -gt 0) {
    Start-Sleep -Milliseconds $DelayMs
  }

  $hideFailedCount = $null
  if ($Hide) { $hideFailedCount = $hideFailed.Count }
  $result = @{ status = 'cancel'; hidden = $hidden; focus = $focus; matched = $matched; hideFailed = $hideFailedCount }

    $captureWatch = [System.Diagnostics.Stopwatch]::StartNew()
    if ($preCovered) {
      # 冻结层已经盖住屏幕，只补抓 DSH 占的那几块，不再整屏重抓。
      # 3C：可选的覆盖层保护默认关闭；打开时只在补抓期间临时收起已知全屏透明层。
      $overlayHeld = @()
      if ($script:overlayGuardEnabled) {
        try { $overlayHeld = @(Hide-CaptureOverlays) } catch { $overlayHeld = @() }
      }
      try {
        $patched = Update-CaptureRects -Hidden $hidden -Bounds $coverBounds
      } finally {
        if ($overlayHeld.Count -gt 0) {
          try { Restore-CaptureOverlays -Held $overlayHeld } catch {
            Write-SnapLog ("overlay guard restore wrapper failed: " + $_.Exception.Message)
          }
        }
      }
      $captureWatch.Stop()
      Write-SnapLog ("patch {0} rects {1}ms" -f $patched, $captureWatch.ElapsedMilliseconds)
    } else {
      # 非预覆盖路径（旧系统或 WDA 不可用）同样应用可选覆盖层保护；自测不隐藏覆盖层。
      $overlayHeld = @()
      if ($script:overlayGuardEnabled -and -not $SelfTest) {
        try { $overlayHeld = @(Hide-CaptureOverlays) } catch { $overlayHeld = @() }
      }
      try {
        $bounds = Copy-ScreenToBuffer
      } finally {
        if ($overlayHeld.Count -gt 0) {
          try { Restore-CaptureOverlays -Held $overlayHeld } catch {
            Write-SnapLog ("overlay guard restore wrapper failed: " + $_.Exception.Message)
          }
        }
      }
      $captureWatch.Stop()
      Write-SnapLog ("capture {0}ms" -f $captureWatch.ElapsedMilliseconds)
    }

    if ($SelfTest) {
      $cropRect = New-Object System.Drawing.Rectangle(10, 10, 320, 200)
      $crop = $script:snap.bitmap.Clone($cropRect, $script:snap.bitmap.PixelFormat)
      try {
        $crop.Save($OutPath, [System.Drawing.Imaging.ImageFormat]::Png)
        $script:snap.saved = $true
      } finally {
        $crop.Dispose()
      }
      if ($script:snap.saved) { $result.status = 'ok' }
      # 自测模式走的也是同一套隐藏逻辑，不能提前 return 把 DSH 留成透明层：
      # 窗口看不见却还能点到，用户会以为程序挂了。
      if ($hidden.Count -gt 0) {
        Restore-TargetWindows -Hidden $hidden -Focus $focus -RestoreFocus:$restoreFocus | Out-Null
        $hidden.Clear()
        $result.hidden = @()
      }
      return $result
    }

    $form = Ensure-Form
    if ($preCovered) {
      # 只重绘补抓过的那几块（Invalidate 已经在 Update-CaptureRects 里做过）
      $script:snap.painted = ($patched -le 0)
      $script:snap.shownAt = Get-Date
      [System.Windows.Forms.Application]::DoEvents()
    } else {
      $form.Bounds = New-Object System.Drawing.Rectangle($bounds.Left, $bounds.Top, $bounds.Width, $bounds.Height)
      $script:snap.painted = $false
      $script:snap.shownAt = Get-Date
      $form.Show()
      $form.Activate()
      [System.Windows.Forms.Application]::DoEvents()
    }

    # 等冻结画面真正画出来再还原 DSH，否则会看到 DSH 闪一下
    $paintDeadline = [DateTime]::Now.AddMilliseconds(500)
    # 用户按 Esc 提前关掉冻结层时别再等它重绘（否则白等 500ms）
    while (-not $script:snap.painted -and $form.Visible -and [DateTime]::Now -lt $paintDeadline) {
      [System.Windows.Forms.Application]::DoEvents()
      Start-Sleep -Milliseconds 2
    }
    # 画面稳定了才接受拖框
    $script:snap.ready = $true

    # 冻结画面已经盖住屏幕，这时再还原 DSH 就看不到它闪一下。
    # 还原后把焦点交回冻结窗口：这样“上一个前台窗口”是 DSH，
    # 冻结窗口关闭时系统会把焦点自然还给 DSH，不需要事后抢焦点。
    if ($hidden.Count -gt 0) {
      try {
        $restored = Restore-TargetWindows -Hidden $hidden -Focus $focus -RestoreFocus:$restoreFocus
        Write-SnapLog ("restore windows={0} focus={1}" -f $restored, $focus)
        # 趁冻结画面还盖着屏幕，强制 DSH 立刻重绘一遍：
        # Electron 窗口重新显示后第一帧常常是白的，不在这里画掉，画面一关就是白闪。
        foreach ($entry in $hidden) {
          try {
            [SnapDpi]::RedrawWindow([IntPtr]$entry.hwnd, [IntPtr]::Zero, [IntPtr]::Zero, 0x0181) | Out-Null
          } catch { }
        }
        # 等 DWM 把还原后的窗口合成完，否则冻结画面一关会露出白色首帧。
        # 这里必须继续跑消息循环，否则这 200ms 内用户的拖框会卡住。
        try { [SnapDpi]::DwmFlush() | Out-Null } catch { }
        $settleDeadline = [DateTime]::Now.AddMilliseconds(200)
        while ([DateTime]::Now -lt $settleDeadline) {
          [System.Windows.Forms.Application]::DoEvents()
          Start-Sleep -Milliseconds 4
        }
        $result.hidden = @()
        # 标记已还原：后面任何异常都不该再还原一次，否则会重复 SetWindowPos /
        # SetForegroundWindow，把用户刚切过去的焦点抢回来。
        $windowsRestored = $true
      } catch {
        Write-SnapLog ("restore error: " + $_.Exception.Message)
        # 交给外层 catch 再恢复一次；不能吞掉异常后继续按成功流程返回。
        throw
      }
      $form.Activate()
      [System.Windows.Forms.Application]::DoEvents()
    }

    while ($form.Visible) {
      [System.Windows.Forms.Application]::DoEvents()
      Start-Sleep -Milliseconds 1
    }
    $form.Hide()

    # 取消时可选地把整张冻结画面存下来，排查「DSH 有没有被截进去」。
    # 默认关闭：存 16MB PNG 要 ~200ms，会拖慢取消的响应。
    if (-not $script:snap.saved -and $hidden.Count -gt 0 -and $env:DSH_SCREENSHOT_FRAME_DUMP -eq '1') {
      try {
        $dump = Join-Path $env:TEMP 'dsh-print-screen-last-frame.png'
        $script:snap.bitmap.Save($dump, [System.Drawing.Imaging.ImageFormat]::Png)
        Write-SnapLog ("frame dumped: " + $dump)
      } catch {
        Write-SnapLog ("frame dump failed: " + $_.Exception.Message)
      }
    }

    if ($script:snap.saved) { $result.status = 'ok' }
    return $result
  } catch {
    $captureError = $_
    $restoreRetryError = $null
    # 隐藏、覆盖、抓屏、恢复中的任何异常都走这里；先尽力恢复全部目标。
    if (-not $windowsRestored -and $hidden.Count -gt 0) {
      try {
        Restore-TargetWindows -Hidden $hidden -Focus $focus -RestoreFocus:$restoreFocus | Out-Null
      } catch {
        $restoreRetryError = $_
        Write-SnapLog ("restore retry failed: " + $_.Exception.Message)
      }
    }
    try { Close-SnapForm } catch { }
    if ($null -ne $restoreRetryError) {
      throw ("{0}; restore retry also failed: {1}" -f $captureError.Exception.Message, $restoreRetryError.Exception.Message)
    }
    throw $captureError
  }
}

# 4A：无论成功、取消、自测还是异常，每次 Invoke-Capture 结束都释放冻结窗体，
# 下一轮由 Ensure-Form 新建。
function Invoke-Capture {
  param(
    [Parameter(Mandatory = $true)][string]$OutPath,
    [bool]$Hide = $true,
    [int]$DelayMs = 30,
    [string]$OnlyProcess = 'DeepSeek Harness',
    [bool]$SelfTest = $false
  )
  try {
    Invoke-CaptureCore @PSBoundParameters
  } finally {
    try { Reset-SnapForm } catch { }
  }
}

$stdin = [Console]::OpenStandardInput()
$stdout = [Console]::Out

# 预热：冻结层第一次 Show + Paint 要 ~200ms（WinForms/GDI 一次性初始化）。
# 现在冻结层是先盖屏幕再抓屏，这 200ms 就是一片全黑，所以必须在启动时
# 在屏幕外把它做掉；顺便把位图缓冲也分配好。
try {
  $null = Copy-ScreenToBuffer
  $warm = Ensure-Form
  $warm.Bounds = New-Object System.Drawing.Rectangle(-32000, -32000, 800, 600)
  $script:snap.shownAt = Get-Date
  $script:snap.painted = $false
  $warm.Show()
  for ($i = 0; $i -lt 30; $i++) {
    [System.Windows.Forms.Application]::DoEvents()
    Start-Sleep -Milliseconds 5
  }
  $warm.Hide()
  [System.Windows.Forms.Application]::DoEvents()
  Write-SnapLog ("warm-up done painted={0}" -f $script:snap.painted)
} catch {
  Write-SnapLog ('warm-up failed: ' + $_.Exception.Message)
  # 预热失败也要把窗口收起来，别在屏幕外留一个黑窗
  try { Ensure-Form | ForEach-Object { $_.Hide() } } catch { }
} finally {
  # 预热本身已经 Show 过一次。无论预热成功或失败，都不能让这个窗体进入
  # 第一次正式截图；程序集和 GDI 的 JIT 预热收益保留，窗体则重新创建。
  try { Reset-SnapForm } catch { }
}

# 全局热键：注册在本线程的消息队列上（hWnd = 0），主循环用 PeekMessage 取
# WM_HOTKEY，不需要窗口过程。这样 DSH 没有焦点时（用户在看浏览器、行情软件）
# 快捷键照样能触发截图——渲染层的 keydown 只能在自己窗口有焦点时收到。
# MOD_ALT(1) | MOD_CONTROL(2) | MOD_NOREPEAT(0x4000)，VK '1' = 0x31
$hotkeyRegistered = $false
try {
  $hotkeyRegistered = [SnapDpi]::RegisterHotKey([IntPtr]::Zero, 1, 0x4003, 0x31)
} catch {
  $hotkeyRegistered = $false
}
Write-SnapLog ("helper ready v0.6.0 (cover-first, global hotkey={0}, overlay-guard={1})" -f $hotkeyRegistered, $script:overlayGuardEnabled)
$stdout.WriteLine('ready')
$stdout.Flush()

$msgBuffer = [System.Runtime.InteropServices.Marshal]::AllocHGlobal(64)
$readBuffer = New-Object byte[] 8192
$carry = ''
$pendingRead = $stdin.ReadAsync($readBuffer, 0, $readBuffer.Length)
$running = $true

# 取走队列里所有 WM_HOTKEY（PM_REMOVE = 1），返回取到几次
function Take-Hotkey {
  $count = 0
  while ([SnapDpi]::PeekMessage($script:msgBuffer, [IntPtr]::Zero, 0x0312, 0x0312, 1)) { $count++ }
  return $count
}

while ($running) {
  if ((Take-Hotkey) -gt 0) {
    Write-SnapLog 'hotkey triggered'
    $stdout.WriteLine('hotkey|1')
    $stdout.Flush()
  }

  if (-not $pendingRead.IsCompleted) {
    Start-Sleep -Milliseconds 20
    continue
  }

  $read = $pendingRead.GetAwaiter().GetResult()
  if ($read -le 0) { break }
  $carry += [System.Text.Encoding]::ASCII.GetString($readBuffer, 0, $read)
  $pendingRead = $stdin.ReadAsync($readBuffer, 0, $readBuffer.Length)

  while ($running) {
    $index = $carry.IndexOf("`n")
    if ($index -lt 0) { break }
    $line = $carry.Substring(0, $index).Trim()
    $carry = $carry.Substring($index + 1)
    if ($line -eq '') { continue }
    if ($line -eq 'exit') { $running = $false; break }

    $parts = $line.Split('|')
    if ($parts.Length -lt 4) { continue }
    $id = $parts[0]
    try {
      $hide = $parts[1] -eq '1'
      $delay = [int]$parts[2]
      $outPath = [System.Text.Encoding]::UTF8.GetString([System.Convert]::FromBase64String($parts[3]))
      $processName = 'DeepSeek Harness'
      if ($parts.Length -ge 5 -and $parts[4] -ne '') {
        $processName = [System.Text.Encoding]::UTF8.GetString([System.Convert]::FromBase64String($parts[4]))
      }
      $selfTest = $parts.Length -ge 6 -and $parts[5] -eq '1'
      $result = Invoke-Capture -OutPath $outPath -Hide $hide -DelayMs $delay -OnlyProcess $processName -SelfTest $selfTest
      $matchedText = ''
      if ($null -ne $result.matched) { $matchedText = [string]$result.matched }
      $hideFailedText = ''
      if ($null -ne $result.hideFailed) { $hideFailedText = [string]$result.hideFailed }
      Write-SnapLog ("request status={0} hide={1} matched={2} hideFailed={3}" -f $result.status, $hide, $matchedText, $hideFailedText)
      # 窗口在抓屏后就已经还原了；这里只记录一下，不做任何抢占，
      # 以免影响用户之后正常切换到别的窗口。
      $stdout.WriteLine("$id|$($result.status)|$matchedText|$hideFailedText")
      $stdout.Flush()
      if ($result.focus -ne [IntPtr]::Zero) {
        $foreground = Get-ForegroundTitle
        Write-SnapLog ("after close fg len={0}" -f ([string]$foreground).Length)
      }
    } catch {
      $message = [System.Convert]::ToBase64String([System.Text.Encoding]::UTF8.GetBytes($_.Exception.Message))
      Write-SnapLog ("request error: " + $_.Exception.Message)
      $stdout.WriteLine("$id|error|$message")
    }
    $stdout.Flush()
    # 抓屏期间按下的热键不算数：清掉，避免截完立刻又弹一次
    Take-Hotkey | Out-Null
  }
}

try { [SnapDpi]::UnregisterHotKey([IntPtr]::Zero, 1) | Out-Null } catch { }
