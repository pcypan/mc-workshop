#!/usr/bin/env pwsh
<#
.SYNOPSIS
    MC模组工坊 一键发版（方案 B：GitHub CI 构建为唯一真源）。

.DESCRIPTION
    把「升版本 → 跑测试 → 提交打 tag → 等 CI 出包 → 校验哈希 → 同步更新源」
    串成一次命令。哈希不再需要人工回填：

      * CI 在出包那一步用安装包真实 SHA256 生成并提交 docs/version.json
        （见 .github/workflows/release.yml 的 Publish update manifest）；
      * 客户端默认更新源就指向该文件（lib/core/update_checker.dart）；
      * 本脚本只做「发版 + 验证 + 过渡期同步旧仓库/夸克」这三件事。

.PARAMETER Version
    目标版本，如 1.10.24。省略则以当前 pubspec 版本发版（不升版）。
    build 号（+N）自动 +1。

.PARAMETER Notes
    更新说明，写入 docs/version.template.json 的 notes。
    省略则沿用模板里现有的 notes。

.PARAMETER SkipTests
    跳过 flutter analyze / flutter test（不建议）。

.PARAMETER SkipQuark
    跳过夸克网盘上传。

.PARAMETER QuarkCli
    quark_cli.py 路径；默认从 $env:QUARK_CLI 或常见位置探测。

.PARAMETER QuarkConfig
    夸克 MCP 的 config.json 路径（内含 cookie 字段）；默认从 $env:QUARK_CONFIG 或
    ~/.workbuddy/mcp-servers/quark-nd-mcp/config.json 取。找到时会用它作为
    夸克上传后端（scripts/quark_upload.py），没有 quark_cli.py 也能传。

.PARAMETER DryRun
    只打印计划，不写文件、不提交、不推送。

.EXAMPLE
    pwsh -File tools/release.ps1 -Version 1.10.24 -Notes "v1.10.24：修 xxx"

.EXAMPLE
    pwsh -File tools/release.ps1 -DryRun
#>
[CmdletBinding()]
param(
  [string]$Version = '',
  [string]$Notes = '',
  [switch]$SkipTests,
  [switch]$SkipQuark,
  [string]$QuarkCli = '',
  [string]$QuarkConfig = '',
  [switch]$DryRun
)

$ErrorActionPreference = 'Stop'
try { [Console]::OutputEncoding = [Text.Encoding]::UTF8 } catch {}

# ---------------------------------------------------------------- 基础工具

$RepoRoot = Split-Path -Parent $PSScriptRoot
if (-not (Test-Path (Join-Path $RepoRoot 'pubspec.yaml'))) {
  $RepoRoot = 'E:\mc_localizer_flutter'
}
Set-Location $RepoRoot

$Flutter = if ($env:FLUTTER_BIN) { $env:FLUTTER_BIN } else { 'E:\flutter\bin\flutter.bat' }
$step = 0
function Step($msg) {
  $script:step++
  Write-Host ''
  Write-Host ("[" + $script:step + "] " + $msg) -ForegroundColor Cyan
}
function Ok($msg)   { Write-Host ("    OK   " + $msg) -ForegroundColor Green }
function Info($msg) { Write-Host ("    ..   " + $msg) -ForegroundColor DarkGray }
function Warn($msg) { Write-Host ("    !!   " + $msg) -ForegroundColor Yellow }
function Die($msg)  { Write-Host ("    XX   " + $msg) -ForegroundColor Red; throw $msg }

$GitExe = 'git'

# origin 里内嵌了 token（gh-proxy 形式），这里只取出来用，绝不打印
function Get-RepoToken {
  $url = (& git remote get-url origin) -join ''
  if ($url -match 'x-access-token:([^@]+)@') { return $matches[1] }
  if ($env:GITHUB_TOKEN) { return $env:GITHUB_TOKEN }
  return ''
}
function Get-ApiHeaders {
  $h = @{ Accept = 'application/vnd.github+json'; 'User-Agent' = 'mcw-release' }
  $tok = Get-RepoToken
  if ($tok) { $h.Authorization = 'token ' + $tok }
  return $h
}

$Owner = 'pcypan'
$Repo  = 'mc-workshop'
$ApiRepo = "https://api.github.com/repos/$Owner/$Repo"

# ---------------------------------------------------------------- 0 前置检查

Step '前置检查'
if (-not (Test-Path $Flutter)) { Die "找不到 flutter：$Flutter（可用 `$env:FLUTTER_BIN 覆盖）" }
Ok "flutter = $Flutter"

$branch = (& git rev-parse --abbrev-ref HEAD) -join ''
if ($branch.Trim() -ne 'main') { Die "当前分支是 $branch，发版必须在 main 上" }
Ok '分支 = main'

$dirty = (& git status --porcelain) | Where-Object { $_ -notmatch '^\?\?' }
if ($dirty) {
  Warn '工作区有未提交改动：'
  $dirty | ForEach-Object { Info $_ }
  if (-not $DryRun) { Die '先提交或 stash，再发版（脚本不做隐式提交）' }
} else {
  Ok '工作区干净'
}

$pubspec = Get-Content 'pubspec.yaml' -Raw -Encoding UTF8
if ($pubspec -notmatch '(?m)^version:\s*([0-9]+\.[0-9]+\.[0-9]+)(?:\+([0-9]+))?') {
  Die 'pubspec.yaml 里找不到 version'
}
$curVersion = $matches[1]
$curBuild = if ($matches[2]) { [int]$matches[2] } else { 0 }

if ($Version) {
  if ($Version -notmatch '^[0-9]+\.[0-9]+\.[0-9]+$') { Die "版本号格式应为 x.y.z：$Version" }
  $targetVersion = $Version
} else {
  $targetVersion = $curVersion
}
$targetBuild = if ($targetVersion -eq $curVersion) { $curBuild } else { $curBuild + 1 }
Info "当前 $curVersion+$curBuild → 目标 $targetVersion+$targetBuild"

$tagName = "v$targetVersion"
$tagExists = (& git tag -l $tagName) -join ''
if ($tagExists.Trim()) {
  if ($DryRun) { Warn "tag $tagName 已存在（DryRun 继续演练后续步骤）" }
  else { Die "tag $tagName 已存在（要重发请先 git tag -d / push --delete）" }
}

# ---------------------------------------------------------------- 1 升版本

if ($targetVersion -ne $curVersion -or $targetBuild -ne $curBuild) {
  Step "升版本 $curVersion+$curBuild → $targetVersion+$targetBuild"
  if ($DryRun) {
    Info '(DryRun) 将改写 pubspec.yaml，并运行 scripts/version_sync.py --apply'
  } else {
    $newPubspec = $pubspec -replace '(?m)^version:\s*[0-9]+\.[0-9]+\.[0-9]+(?:\+[0-9]+)?', "version: $targetVersion+$targetBuild"
    [System.IO.File]::WriteAllText((Join-Path $RepoRoot 'pubspec.yaml'), $newPubspec, [Text.UTF8Encoding]::new($false))
    & python scripts/version_sync.py --apply
    if ($LASTEXITCODE -ne 0) { Die 'version_sync.py --apply 失败' }
    Ok 'pubspec / app_config / inno / 模板 版本号已同步'
  }
} else {
  Step '版本号未变，跳过升版'
}

if ($Notes) {
  if ($DryRun) { Info '(DryRun) 将把 notes 写入 docs/version.template.json' }
  else {
    $tplPath = Join-Path $RepoRoot 'docs/version.template.json'
    # 用 python 原地改 notes 字段：PowerShell 5.1 的 Get-Content -Raw 默认按 ANSI
    # 读无 BOM 的 UTF-8（中文注释会读成乱码写回，pubspec.yaml 曾被写坏），
    # ConvertTo-Json 还会把整个模板重排成 PowerShell 风格。
    $env:MCW_RELEASE_NOTES = $Notes
    & python -c "import json,os; p=r'$tplPath'; d=json.load(open(p,encoding='utf-8-sig')); d['notes']=os.environ['MCW_RELEASE_NOTES']; open(p,'w',encoding='utf-8',newline='\n').write(json.dumps(d,ensure_ascii=False,indent=2)+'\n')"
    $notesRc = $LASTEXITCODE
    Remove-Item Env:MCW_RELEASE_NOTES -ErrorAction SilentlyContinue
    if ($notesRc -ne 0) { Die '写 notes 到模板失败' }
    Ok 'notes 已写入模板'
  }
} else {
  # CI 的 Publish update manifest 会把模板里的 notes 原样写进 docs/version.json，
  # 不传 -Notes 就会把上一个版本的更新说明带进新版本清单（用户看到的「新版本」写着旧说明）。
  # 只要模板 notes 还带着别的版本号前缀，就拒绝发版。
  $tplPath = Join-Path $RepoRoot 'docs/version.template.json'
  $tplNotes = ''
  if (Test-Path $tplPath) {
    try { $tplNotes = [string](Get-Content $tplPath -Raw -Encoding UTF8 | ConvertFrom-Json).notes } catch {}
  }
  if (-not $tplNotes.Trim()) {
    Die 'docs/version.template.json 的 notes 为空：发版必须用 -Notes 写本版本更新说明'
  }
  if ($tplNotes -match '^v([0-9]+\.[0-9]+\.[0-9]+)' -and $Matches[1] -ne $targetVersion) {
    Die ("模板 notes 仍是 v" + $Matches[1] + " 的旧说明，目标是 v$targetVersion：请用 -Notes 更新本版本说明")
  }
  Info '未传 -Notes，沿用模板里已是本版本的更新说明'
}

Step '版本号一致性校验'
& python scripts/version_sync.py --check
if ($LASTEXITCODE -ne 0) { Die '版本号不一致，见上方输出' }
Ok '四处版本号一致'

# ---------------------------------------------------------------- 2 质量门

if (-not $SkipTests) {
  Step 'flutter analyze'
  if ($DryRun) { Info '(DryRun) 跳过' } else {
    & $Flutter analyze 2>&1 | Select-Object -Last 3
    if ($LASTEXITCODE -ne 0) { Die 'analyze 未通过' }
    Ok 'analyze 通过'
  }

  Step 'flutter test（全量）'
  if ($DryRun) { Info '(DryRun) 跳过' } else {
    $log = 'build\test_release_' + (Get-Date -Format 'HHmmss') + '.log'
    New-Item -ItemType Directory -Force -Path 'build' | Out-Null
    & $Flutter test > $log 2>&1
    $tail = Get-Content $log -Tail 1
    if ($LASTEXITCODE -ne 0) { Die "测试未通过，日志：$log（末行：$tail）" }
    Ok "测试通过：$tail"
  }
} else {
  Step '跳过质量门（-SkipTests）'
  Warn '未经测试就发版'
}

# ---------------------------------------------------------------- 3 提交 + tag

Step "提交并打 tag $tagName"
if ($DryRun) {
  Info "(DryRun) git commit -m 'release: $tagName' / git tag -a $tagName / push"
} else {
  # PowerShell 5.1 + ErrorActionPreference=Stop 会把 git 写 stderr 的
  # LF/CRLF warning 当成 NativeCommandError 直接终止脚本；合并到 success 流再判退出码。
  & git add -A 2>$null | Out-Null
  if ($LASTEXITCODE -ne 0) { Die 'git add -A 失败' }
  $staged = (& git status --porcelain)
  if ($staged) {
    $msg = "release: $tagName"
    if ($Notes) { $msg += "`n`n$Notes" }
    & git -c user.name='pcypan' -c user.email='pcypan@users.noreply.github.com' commit -m $msg 2>$null | Select-Object -Last 1
  } else {
    Info '无改动可提交（发布既有提交）'
  }
  & git push origin main 2>$null | Select-Object -Last 1
  if ($LASTEXITCODE -ne 0) { Die 'push main 失败' }
  & git tag -a $tagName -m $tagName
  & git push origin $tagName 2>$null | Select-Object -Last 1
  if ($LASTEXITCODE -ne 0) { Die 'push tag 失败' }
  Ok "已推送 main 与 $tagName"
}

if ($DryRun) {
  Write-Host ''
  Write-Host 'DryRun 结束：以上为将要执行的动作，未做任何改动。' -ForegroundColor Yellow
  return
}

# ---------------------------------------------------------------- 4 等 CI

Step '等待 GitHub Actions release 完成'
$headers = Get-ApiHeaders
$run = $null
$deadline = (Get-Date).AddMinutes(20)
$runId = ''
while ((Get-Date) -lt $deadline) {
  Start-Sleep -Seconds 15
  $runs = Invoke-RestMethod -Uri "$ApiRepo/actions/runs?per_page=20" -Headers $headers -TimeoutSec 40
  $cand = $runs.workflow_runs |
    Where-Object { $_.name -eq 'release' -and $_.head_branch -eq $tagName } |
    Sort-Object created_at -Descending |
    Select-Object -First 1
  if (-not $cand) { Info 'CI 尚未创建 run，继续等…'; continue }
  $runId = $cand.id
  if ($cand.status -eq 'completed') { $run = $cand; break }
  Info ("run " + $cand.id + " 状态 " + $cand.status + ' …')
}

if (-not $run) { Die "等待 CI 超时（run=$runId）。手动看：https://github.com/$Owner/$Repo/actions" }
if ($run.conclusion -ne 'success') {
  $jobs = Invoke-RestMethod -Uri "$ApiRepo/actions/runs/$runId/jobs" -Headers $headers -TimeoutSec 40
  $bad = @()
  foreach ($j in $jobs.jobs) {
    foreach ($s in $j.steps) { if ($s.conclusion -eq 'failure') { $bad += ($j.name + ' / ' + $s.name) } }
  }
  Warn ("失败步骤：" + ($bad -join '；'))
  # 此时 main 与 tag 都已推上去，下次同版本重跑会被「tag 已存在」挡住。
  # 把清理命令直接打出来，别让人自己翻 git 命令。
  Info 'CI 失败后要重发同一版本，先清理远端 tag（本地 tag 可留可不留）：'
  Info "  git push origin :refs/tags/$tagName"
  Info "  git tag -d $tagName   # 若本地也想要干净"
  Info "然后处理失败原因，重新执行本脚本"
  Die "CI 失败（run $runId）"
}
Ok "CI 成功（run $runId）"

# ---------------------------------------------------------------- 5 资产与哈希

Step '读取发布资产与真实哈希'
$rel = Invoke-RestMethod -Uri "$ApiRepo/releases/tags/$tagName" -Headers $headers -TimeoutSec 40
$exeAsset = $rel.assets | Where-Object { $_.name -like '*.exe' } | Select-Object -First 1
$zipAsset = $rel.assets | Where-Object { $_.name -like '*.zip' } | Select-Object -First 1
if (-not $exeAsset) { Die '发布里没有 exe 资产' }
$exeSha = ($exeAsset.digest -replace 'sha256:', '').ToLower()
Info ("{0}  {1:N0} B" -f $exeAsset.name, $exeAsset.size)
Info ("{0}  {1:N0} B" -f $zipAsset.name, $zipAsset.size)
Ok "安装包 sha256 = $exeSha"

# ---------------------------------------------------------------- 6 校验线上清单

Step '校验线上 docs/version.json（CI 已自动提交）'
$rawUrl = "https://gh-proxy.com/https://raw.githubusercontent.com/$Owner/$Repo/main/docs/version.json"
$manifest = $null
for ($i = 0; $i -lt 12; $i++) {
  try {
    $manifest = Invoke-RestMethod -Uri $rawUrl -TimeoutSec 40
    if ($manifest.version -eq $targetVersion -and ($manifest.sha256 -eq $exeSha)) { break }
  } catch {
    Info 'raw 还没更新（CDN 缓存），重试…'
  }
  Start-Sleep -Seconds 10
}
if (-not $manifest) { Die "读不到线上 version.json：$rawUrl" }
if ($manifest.version -ne $targetVersion) { Die "线上 version.json 版本是 $($manifest.version)，期望 $targetVersion" }
if ($manifest.sha256 -ne $exeSha) { Die "线上 sha256=$($manifest.sha256) ≠ 资产真值 $exeSha" }
Ok "version=$($manifest.version) sha256 一致"

# ---------------------------------------------------------------- 7 下载校验 + 夸克

if (-not $SkipQuark) {
  Step '下载产物、校验并上传夸克'
  $cli = $QuarkCli
  if (-not $cli) { $cli = $env:QUARK_CLI }
  $cfg = $QuarkConfig
  if (-not $cfg) { $cfg = $env:QUARK_CONFIG }
  if (-not $cfg) {
    $cfgGuess = Join-Path $env:USERPROFILE '.workbuddy\mcp-servers\quark-nd-mcp\config.json'
    if (Test-Path $cfgGuess) { $cfg = $cfgGuess }
  }
  if (-not $cli) {
    $guess = Get-ChildItem "$env:APPDATA\..\Local\Doubao\User Data\Default\.doubao\agent_mode\workspace\.sessions" -Filter 'quark_cli.py' -Recurse -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($guess) { $cli = $guess.FullName }
  }
  $hasCli = ($cli -and (Test-Path $cli))
  $hasCfg = ($cfg -and (Test-Path $cfg))
  if (-not $hasCli -and -not $hasCfg) {
    Warn '找不到夸克上传后端（quark_cli.py / quark config.json），跳过夸克上传（需要时用 -QuarkCli 或 -QuarkConfig 指定）'
  } else {
    $stage = Join-Path $env:TEMP ('mcw_' + $targetVersion)
    New-Item -ItemType Directory -Force -Path $stage | Out-Null
    $pairs = @(
      @{ asset = $exeAsset; name = $exeAsset.name; ssh = $exeSha },
      @{ asset = $zipAsset; name = "MC汉化启动器_便携版_v$targetVersion.zip"; ssh = (($zipAsset.digest -replace 'sha256:','').ToLower()) }
    )
    foreach ($p in $pairs) {
      if (-not $p.asset) { continue }
      $out = Join-Path $stage $p.name
      Invoke-WebRequest -Uri $p.asset.browser_download_url -OutFile $out -TimeoutSec 300
      $h = (Get-FileHash -LiteralPath $out -Algorithm SHA256).Hash.ToLower()
      if ($h -ne $p.ssh) { Die "$($p.name) 下载后哈希不符" }
      Ok "$($p.name) 下载校验通过"
      if ($hasCli) {
        & python $cli upload $out '/MC模组汉化器' | Select-Object -First 2 | ForEach-Object { Info $_ }
      } else {
        & python scripts/quark_upload.py --config $cfg --dest '/MC模组汉化器' $out | ForEach-Object { Info $_ }
      }
      if ($LASTEXITCODE -ne 0) { Die "$($p.name) 上传夸克失败" }
    }
    Remove-Item $stage -Recurse -Force -ErrorAction SilentlyContinue
    Ok '夸克已更新'
  }
} else {
  Step '跳过夸克上传（-SkipQuark）'
}

# ---------------------------------------------------------------- 8 门面站（site/index.html）

Step '同步门面站（site/index.html）并发布 GitHub Pages'
$siteNotesFile = Join-Path $env:TEMP ('mcw_site_notes_' + $targetVersion + '.txt')
[System.IO.File]::WriteAllText($siteNotesFile, [string]$manifest.notes, [Text.UTF8Encoding]::new($false))
$siteArgs = @('scripts/sync_site.py', '--version', $targetVersion, '--sha', $exeSha, '--notes-file', $siteNotesFile, '--publish', $Owner)
$mirrorOk = $true
if ($DryRun) {
  Info "(DryRun) 将执行：python $($siteArgs -join ' ')"
} else {
  $siteTok = Get-RepoToken
  if (-not $siteTok) {
    Die '拿不到 GitHub token：门面站发布需要它（origin URL 里应有 x-access-token，或设 GITHUB_TOKEN）'
  }
  # sync_site.py 的 --publish 走 publish_site.py，它只从环境变量读 GITHUB_TOKEN。
  # 之前这里只校验了 $siteTok 却忘了传进子进程环境，导致 Pages 根本没发出去。
  $oldTok = $env:GITHUB_TOKEN
  $env:GITHUB_TOKEN = $siteTok
  try {
    & python @siteArgs 2>&1 | ForEach-Object { Info $_ }
  } finally {
    if ($null -eq $oldTok) { Remove-Item Env:GITHUB_TOKEN -ErrorAction SilentlyContinue } else { $env:GITHUB_TOKEN = $oldTok }
  }
  if ($LASTEXITCODE -ne 0) { Die '门面站同步/发布失败：site/index.html 与线上页面可能还是旧版，修好后重跑 python scripts/sync_site.py --version ... --publish 即可' }
  Ok '门面站已同步并发布'
}
Remove-Item $siteNotesFile -Force -ErrorAction SilentlyContinue

# ---------------------------------------------------------------- 9 门面站回写 main

Step '把门面站改动提交回 main'
if ($DryRun) {
  Info "(DryRun) 将 git commit/push site/index.html"
} else {
  & git add site/index.html 2>$null | Out-Null
  $siteDirty = (& git status --porcelain -- site/index.html)
  if ($siteDirty) {
    & git -c user.name='pcypan' -c user.email='pcypan@users.noreply.github.com' commit -m "chore(release): 门面站同步 v$targetVersion" 2>$null | Select-Object -Last 1
    & git push origin main 2>$null | Select-Object -Last 1
    if ($LASTEXITCODE -ne 0) { Warn '门面站改动推 main 失败（Pages 已发布，下次提交会带上；也可手动 push）' } else { Ok '门面站改动已提交回 main' }
  } else { Info '门面站无改动' }
}

# ---------------------------------------------------------------- 10 过渡：旧更新仓库

Step '同步旧更新仓库（≤1.10.23 客户端仍只认它）'
$mirrorDir = 'D:\mc-workshop-update'
if ($DryRun) {
  Info "(DryRun) 将更新 $mirrorDir/version.json 并 push"
} else {
  $mirrorOk = $false
  $mirrorErr = ''
  $originUrl = (& git remote get-url origin) -join ''
  $mirrorUrl = $originUrl -replace 'mc-workshop\.git', 'mc-workshop-update.git'
  if (-not (Test-Path (Join-Path $mirrorDir '.git'))) {
    & git clone $mirrorUrl $mirrorDir 2>$null | Select-Object -Last 1
  } else {
    & git -C $mirrorDir pull --ff-only 2>$null | Select-Object -Last 1
  }
  $mirrorJson = [ordered]@{
    version = $targetVersion
    url = $manifest.url
    notes = $manifest.notes
    sha256 = $exeSha
    portableUrl = $manifest.portableUrl
    directUrl = $manifest.directUrl
    directUrlFallback = $manifest.directUrlFallback
  } | ConvertTo-Json -Depth 5
  [System.IO.File]::WriteAllText((Join-Path $mirrorDir 'version.json'), $mirrorJson + "`n", [Text.UTF8Encoding]::new($false))
  & git -C $mirrorDir add -A 2>$null | Out-Null
  & git -C $mirrorDir -c user.name='pcypan' -c user.email='pcypan@users.noreply.github.com' commit -m "release: version.json -> $targetVersion (sha256 $($exeSha.Substring(0,8)))" 2>$null | Select-Object -Last 1
  & git -C $mirrorDir push origin main 2>$null | Select-Object -Last 1
  if ($LASTEXITCODE -eq 0) { $mirrorOk = $true } else { $mirrorErr = "git push 退出码 $LASTEXITCODE" }
  if ($mirrorOk) {
    Ok '旧仓库已同步'
  } else {
    # 老客户端（≤1.10.23）只认这个仓库，同步失败等于它们收不到新版。
    # 不能只 Warn：必须让这次发版在汇总里醒目标红，并给出修复后的补跑命令。
    Warn "旧仓库同步失败：$mirrorErr"
    Warn '≤1.10.23 的老客户端还只认 D:\mc-workshop-update/main/version.json，请修好后补跑：'
    Warn "  git -C $mirrorDir push origin main"
  }
}

# ---------------------------------------------------------------- 9 汇总

Write-Host ''
Write-Host '================ 发版完成 ================' -ForegroundColor Green
@(
  @{ k = '版本';       v = $targetVersion },
  @{ k = 'tag';        v = $tagName },
  @{ k = 'CI run';     v = "https://github.com/$Owner/$Repo/actions/runs/$runId" },
  @{ k = '安装包';     v = ("{0}  {1:N0} B" -f $exeAsset.name, $exeAsset.size) },
  @{ k = '安装包 sha'; v = $exeSha },
  @{ k = '便携版';     v = ("{0}  {1:N0} B" -f $zipAsset.name, $zipAsset.size) },
  @{ k = '更新源';     v = $rawUrl },
  @{ k = '门面站';     v = "https://$Owner.github.io/mc-workshop-site/" },
  @{ k = 'Release';    v = $rel.html_url }
) | ForEach-Object { Write-Host ("  {0,-10} {1}" -f $_.k, $_.v) }
if ($mirrorOk -eq $false) {
  Write-Host ''
  Write-Host '  !! 旧更新仓库未同步：≤1.10.23 客户端收不到本次更新。修好后补跑：' -ForegroundColor Red
  Write-Host "     git -C $mirrorDir push origin main" -ForegroundColor Red
}
Write-Host '==========================================' -ForegroundColor Green
