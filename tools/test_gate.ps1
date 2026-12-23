<#
.SYNOPSIS
    flutter test 门禁：全量通过才算过；并发下 flutter_tester 进程级崩溃
    的文件自动单独重跑。

.DESCRIPTION
    背景：Windows 高并发下 flutter_tester.exe 偶发进程级崩溃。已抓到的现场：
    异常代码 0x80000001（guard page violation，栈耗尽信号），故障模块
    flutter_tester.exe，WER 报告与 dump 在 %LOCALAPPDATA%\CrashDumps。
    它与用例逻辑无关，表现是该文件的用例整批 "did not complete"。
    flutter test 没有 --retry，所以这里用默认 reporter 末尾的 "Failing tests:"
    清单识别 did not complete 的文件，用 -j 1 单独重跑（最多 -Retries 次）。

    只重跑 did not complete 的文件；断言失败、加载失败不重跑，避免掩盖真问题。

.PARAMETER Flutter
    flutter 可执行文件路径。

.PARAMETER Retries
    崩溃文件最大重跑次数，默认 2。

.PARAMETER Paths
    仅供自测：传给 flutter test 的路径；默认全量。
#>
[CmdletBinding()]
param(
  [string]$Flutter = $(if ($env:FLUTTER_BIN) { $env:FLUTTER_BIN } else { 'E:\flutter\bin\flutter.bat' }),
  [int]$Retries = 2,
  [string[]]$Paths = @()
)

# 与 release.ps1 一致：按 UTF-8 解码 flutter 输出，否则中文测试名会乱码
try { [Console]::OutputEncoding = [Text.Encoding]::UTF8 } catch {}

function Info($m) { Write-Host ("    ..   " + $m) -ForegroundColor DarkGray }
function Warn($m) { Write-Host ("    !!   " + $m) -ForegroundColor Yellow }
function Ok($m)   { Write-Host ("    OK   " + $m) -ForegroundColor Green }
function Bad($m)  { Write-Host ("    XX   " + $m) -ForegroundColor Red }

if (-not (Test-Path 'build')) { New-Item -ItemType Directory -Force -Path 'build' | Out-Null }

# 解析 flutter test 默认 reporter 末尾的 "Failing tests:" 清单。
# 返回 @{ Crashed = @(did not complete 的文件); Hard = @(其它失败的文件) }
function Get-FailingFiles([string]$logPath) {
  $crashed = New-Object System.Collections.Generic.List[string]
  $hard = New-Object System.Collections.Generic.List[string]
  $inFail = $false
  foreach ($line in (Get-Content $logPath)) {
    if ($line -match '^Failing tests:\s*$') { $inFail = $true; continue }
    if (-not $inFail) { continue }
    if ($line -match '^\s+(.+?_test\.dart): ') {
      $f = $Matches[1].Trim()
      if ($line -match '\(did not complete\)') {
        if (-not $crashed.Contains($f)) { $crashed.Add($f) }
      } elseif (-not $hard.Contains($f)) { $hard.Add($f) }
    }
  }
  return @{ Crashed = @($crashed); Hard = @($hard) }
}

$log = 'build\test_release_' + (Get-Date -Format 'HHmmss') + '.log'
& $Flutter test @Paths > $log 2>&1
if ($LASTEXITCODE -eq 0) {
  Ok ("测试通过：" + (Get-Content $log -Tail 1))
  exit 0
}

$tail = Get-Content $log -Tail 1
$fail = Get-FailingFiles $log
if ($fail.Hard.Count -gt 0 -or $fail.Crashed.Count -eq 0) {
  Bad ("测试未通过，日志：" + $log + "（末行：" + $tail + "）")
  exit 1
}

Warn ("检测到 " + $fail.Crashed.Count + " 个文件进程级中断（did not complete，" +
      "疑似 flutter_tester.exe 崩溃，与用例逻辑无关）：" + ($fail.Crashed -join ', '))
$remaining = @($fail.Crashed)
$passed = $false
for ($attempt = 1; $attempt -le $Retries; $attempt++) {
  $retryLog = 'build\test_retry_' + (Get-Date -Format 'HHmmss') + "_$attempt.log"
  Info ("第 $attempt 次单独重跑（-j 1）：" + ($remaining -join ', '))
  & $Flutter test -j 1 @remaining > $retryLog 2>&1
  if ($LASTEXITCODE -eq 0) {
    Ok ("重跑通过：" + ($remaining -join ', ') + "（日志：" + $retryLog + "）")
    $passed = $true
    break
  }
  $retryFail = Get-FailingFiles $retryLog
  if ($retryFail.Hard.Count -gt 0 -or $retryFail.Crashed.Count -eq 0) { break }
  $remaining = @($retryFail.Crashed)
}
if ($passed) { exit 0 }
Bad ("重跑 " + $Retries + " 次后仍未通过，日志：" + $log + "（重跑日志见 build\test_retry_*.log；末行：" + $tail + "）")
exit 1
