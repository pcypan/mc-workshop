# 内置皮肤重绘流水线：扩写 -> 配方 -> 对账 -> 渲染入 assets。
#
# 用法（项目根目录）：
#   .\tools\regen_pipeline.ps1                       # 全量
#   .\tools\regen_pipeline.ps1 -Limit 6              # 先跑 6 条试水
#   .\tools\regen_pipeline.ps1 -SkipRegen            # 只对账 + 渲染已有结果
#
# 为什么要有这一层：三道程序保证（schema / fromJson / painter）之外，brief 的
# 自然语言槽怎么落到具体字段是模型在做，没有校验。以前这份校验靠人看图，
# 现在卡在对账这一步——断链直接中止，不会把坏配方渲染进 assets。
param(
  [string]$Jobs = 'build\regen_jobs_100.json',
  [string]$Out = 'build\regen\all.json',
  [int]$Concurrency = 5,
  [int]$Limit = 0,
  [switch]$SkipRegen,
  [switch]$SkipApply,
  [switch]$Strict
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path)
Set-Location $root

$py = 'C:\Users\asus\.workbuddy\binaries\python\versions\3.13.12\python.exe'
if (-not (Test-Path $py)) { $py = 'python' }

# Key 不落盘：从旧版明文配置读，或由调用方预先设置 AB_KEY。
if (-not $env:AB_KEY) {
  $cfgPath = Join-Path $env:APPDATA 'com.example\mc_localizer_gen3\config.json'
  if (Test-Path $cfgPath) {
    $cfg = Get-Content -LiteralPath $cfgPath -Raw -Encoding UTF8 | ConvertFrom-Json
    $env:AB_KEY = $cfg.openaiKey
    $env:AB_BASE = $cfg.openaiBase
    $env:AB_MODEL = $cfg.openaiModel
  }
}
if (-not $env:AB_KEY) { throw '缺少 AB_KEY，且未找到 config.json' }

$env:AB_JOBS_FILE = $Jobs
$env:AB_OUT = $Out
$env:AB_CONCURRENCY = "$Concurrency"
if ($Limit -gt 0) { $env:AB_LIMIT = "$Limit" } else { Remove-Item Env:\AB_LIMIT -ErrorAction SilentlyContinue }

if (-not $SkipRegen) {
  Write-Host "[1/3] 扩写 + 出配方 -> $Out" -ForegroundColor Cyan
  flutter test tools\regen_builtin_recipes.dart 2>&1 | Select-String '完成|\[失败\]|--- 进度' | ForEach-Object { $_.Line }
  if ($LASTEXITCODE -ne 0) { throw 'regenerate 失败' }
}

Write-Host '[2/3] brief -> 配方字段对账' -ForegroundColor Cyan
$checkArgs = @('tools\check_recipe_carry.py', $Out, '--dist')
if ($Strict) { $checkArgs += '--strict' }
& $py @checkArgs
$code = $LASTEXITCODE
if ($code -ne 0) {
  Write-Host '[中止] 有断链，不渲染进 assets。看上面 X 行，逐条修 prompt 或重跑该条。' -ForegroundColor Red
  exit 1
}

if (-not $SkipApply) {
  Write-Host '[3/3] 渲染并覆盖 assets\builtin_skins' -ForegroundColor Cyan
  $env:AB_REGEN = $Out
  $env:AB_WRITEBACK = '1'
  flutter test tools\apply_regen_to_assets.dart 2>&1 | Select-String '覆盖|bytes' | ForEach-Object { $_.Line }
  if ($LASTEXITCODE -ne 0) { throw 'apply 失败' }
}

Write-Host '流水线完成。' -ForegroundColor Green
