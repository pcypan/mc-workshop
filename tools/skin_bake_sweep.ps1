# 方向光烘焙扫参：按 (strength, ao) 组合批量重渲染 100 张新增皮肤。
#
# 用法（项目根目录）：
#   pwsh -File tools\skin_bake_sweep.ps1 -Combos "0.08:0,0.12:0,0.16:0"
#   pwsh -File tools\skin_bake_sweep.ps1 -Combos "0.12:0.04,0.12:0.07"
#
# 输出：Output\bake_sweep\s<strength>_a<ao>\ 下的 PNG。
# 不写 assets\builtin_skins，避免把成品覆盖成实验值。
# 度量另用 tools\skin_baseline.py 跑，见 tools\bake_sweep_report.py。
param(
    [Parameter(Mandatory = $true)][string]$Combos,
    [string]$Recipes = 'tools/replacement_recipes.json',
    [int]$Limit = 0
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
Set-Location $root

$spec = $Recipes
if ($Limit -gt 0) { $spec = "$Recipes@$Limit" }

foreach ($c in $Combos.Split(',')) {
    $c = $c.Trim()
    if (-not $c) { continue }
    $parts = $c.Split(':')
    $s = $parts[0]
    $a = if ($parts.Length -gt 1) { $parts[1] } else { '0' }
    $tag = "s${s}_a${a}".Replace('.', '')
    $out = "Output\bake_sweep\$tag"
    Write-Host "=== strength=$s ao=$a -> $out ==="

    $env:MC_RECIPE_FILES = $spec
    $env:MC_OUT_DIR = $out
    $env:SKIN_BAKE_STRENGTH = $s
    $env:SKIN_BAKE_AO = $a

    flutter test tools/render_builtin_recipes.dart 2>&1 |
        Select-String -Pattern '已渲染|All tests passed|Some tests failed|Error' |
        ForEach-Object { Write-Host "  $_" }
    if ($LASTEXITCODE -ne 0) { throw "渲染失败：$tag" }
}

Remove-Item Env:MC_RECIPE_FILES, Env:MC_OUT_DIR, Env:SKIN_BAKE_STRENGTH, Env:SKIN_BAKE_AO -ErrorAction SilentlyContinue
Write-Host '全部组合渲染完成。'
