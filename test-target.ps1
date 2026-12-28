$ErrorActionPreference = 'Stop'

# 1A regression: Web profile browser titles and false-positive guards.
$helper = Join-Path $PSScriptRoot 'helper.ps1'
$tokens = $null
$errors = $null
$ast = [System.Management.Automation.Language.Parser]::ParseFile($helper, [ref]$tokens, [ref]$errors)
if ($errors.Count -gt 0) { throw "helper.ps1 parse error: $($errors[0].Message)" }
$functionAst = @($ast.FindAll({
  param($node)
  $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'Test-BrowserDshTitle'
}, $true)) | Select-Object -First 1
if ($null -eq $functionAst) { throw 'helper.ps1: Test-BrowserDshTitle not found' }
. ([scriptblock]::Create($functionAst.Extent.Text))

$zw = [char]0x200B
$edge = "Microsoft" + $zw + "Edge"
$trueCases = @(
  @{ Process = 'chrome'; Title = '会话标题 - DeepSeek Harness - Google Chrome' },
  @{ Process = 'chrome'; Title = 'dsh-Print Screen 插件 — DeepSeek Harness - Google Chrome' },
  @{ Process = 'chrome'; Title = '会话 - 复盘 — DeepSeek Harness - Google Chrome' },
  @{ Process = 'chrome'; Title = 'DeepSeek Harness - Google Chrome' },
  @{ Process = 'msedge'; Title = '会话标题 - DeepSeek Harness - Microsoft Edge' },
  @{ Process = 'msedge'; Title = "会话标题 - DeepSeek Harness - Work - $edge" },
  @{ Process = 'msedge'; Title = "dsh-Print Screen 插件 — DeepSeek Harness - Work - $edge" },
  @{ Process = 'msedge'; Title = "会话标题 - DeepSeek Harness - Work-Home - $edge" },
  @{ Process = 'msedge'; Title = "会话标题 - DeepSeek Harness - Work - Personal - $edge" },
  @{ Process = 'msedge'; Title = "DeepSeek Harness - Microsoft$zw Edge" },
  @{ Process = 'msedge'; Title = "会话标题 - DeepSeek Harness and 1 more page - Work - $edge" },
  @{ Process = 'msedge'; Title = "会话标题 - DeepSeek Harness and 2 more pages - Work - $edge" },
  @{ Process = 'msedge'; Title = "会话标题 - DeepSeek Harness 和另外 1 个页面 - 个人 - $edge" },
  @{ Process = 'msedge'; Title = "dsh-Print Screen 插件 — DeepSeek Harness 和另外 1 个页面 - 个人 - $edge" },
  @{ Process = 'msedge'; Title = "会话标题 - DeepSeek Harness 和另外 2 个标签页 - Work - Personal - $edge" },
  @{ Process = 'firefox'; Title = '会话标题 - DeepSeek Harness - Mozilla Firefox' },
  @{ Process = 'firefox'; Title = 'dsh-Print Screen 插件 — DeepSeek Harness - Mozilla Firefox' },
  @{ Process = 'firefox'; Title = '会话标题 - DeepSeek Harness - Mozilla Firefox Private Browsing' },
  @{ Process = 'brave'; Title = '会话标题 - DeepSeek Harness - Brave' },
  @{ Process = 'vivaldi'; Title = '会话标题 - DeepSeek Harness - Vivaldi' },
  @{ Process = 'opera'; Title = '会话标题 - DeepSeek Harness - Opera GX' },
  @{ Process = 'opera'; Title = '会话标题 - DeepSeek Harness - Opera' },
  @{ Process = 'chromium'; Title = '会话标题 - DeepSeek Harness - Chromium' },
  @{ Process = 'chrome'; Title = '会话标题 - DeepSeek Harness - Google Chrome - Incognito' },
  @{ Process = 'CHROME'; Title = 'session - deepseek harness - google chrome' }
)
$falseCases = @(
  @{ Process = 'chrome'; Title = '' },
  @{ Process = 'chrome'; Title = '新标签页 - Google Chrome' },
  @{ Process = 'chrome'; Title = 'DeepSeek Harness 文档 - Google Chrome' },
  @{ Process = 'chrome'; Title = 'dsh-Print Screen 插件 — DeepSeek Harness 文档 - Google Chrome' },
  @{ Process = 'chrome'; Title = 'DeepSeek Harness - Google Docs - Google Chrome' },
  @{ Process = 'chrome'; Title = 'not DeepSeek Harness - Google Chrome' },
  @{ Process = 'chrome'; Title = 'DeepSeek Harness - Notepad' },
  @{ Process = 'chrome'; Title = 'Fake - DeepSeek Harness' },
  @{ Process = 'msedge'; Title = "DeepSeek Harness - Microsoft${zw}Edge Extra" },
  @{ Process = 'chrome'; Title = 'DeepSeek Harness - Some Other Browser' },
  @{ Process = 'chrome'; Title = 'DeepSeek Harness - Microsoft Edge' },
  @{ Process = 'msedge'; Title = "DeepSeek Harness 文档 - Work - $edge" },
  @{ Process = 'msedge'; Title = "DeepSeek Harness and one more page - Work - $edge" },
  @{ Process = 'msedge'; Title = "DeepSeek Harness and 1 more page - Microsoft$zw Edge Extra" },
  @{ Process = 'arc'; Title = 'DeepSeek Harness - Google Chrome' },
  @{ Process = 'msedge'; Title = "新标签页 - $edge" }
)

foreach ($case in $trueCases) {
  if (-not (Test-BrowserDshTitle -Title $case.Title -ProcessName $case.Process)) { throw "expected browser title match: $($case.Process) / $($case.Title)" }
}
foreach ($case in $falseCases) {
  if (Test-BrowserDshTitle -Title $case.Title -ProcessName $case.Process) { throw "unexpected browser title match: $($case.Process) / $($case.Title)" }
}

Write-Output ("ok - browser title matching: {0} true, {1} false cases" -f $trueCases.Count, $falseCases.Count)
