# fde_runner.ps1 — 墙钟守夜（客观证据层）
# 作用：每 60 秒写心跳；若 10 分钟没有新的 DONE/QUEUE 变动，写 STALL 标记。
# 到 RUN UNTIL 自动退出。它不驱动 LLM，只负责让"到底干没干活"可被审计。
# 用法: pwsh fde_runner.ps1 -Until "2026-12-07 14:00" -StallMinutes 10

param(
  [string]$Until = "",
  [int]$StallMinutes = 10
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $MyInvocation.MyCommand.Path
$state = Join-Path $root 'state'
$beatFile = Join-Path $state 'heartbeat.json'
$stallFile = Join-Path $state 'STALL.log'
$doneFile = Join-Path $state 'DONE.jsonl'
$queueFile = Join-Path $state 'QUEUE.jsonl'

if ($Until) {
  $untilDt = [datetime]::ParseExact($Until, 'yyyy-MM-dd HH:mm', $null)
} else {
  $untilDt = (Get-Date).AddHours(2)
}

while ((Get-Date) -lt $untilDt) {
  $lastWrite = $null
  foreach ($f in @($doneFile, $queueFile)) {
    if (Test-Path -LiteralPath $f) {
      $t = (Get-Item -LiteralPath $f).LastWriteTime
      if (-not $lastWrite -or $t -gt $lastWrite) { $lastWrite = $t }
    }
  }
  $idleMin = if ($lastWrite) { [int]((Get-Date) - $lastWrite).TotalMinutes } else { 999 }
  $pending = 0
  if (Test-Path -LiteralPath $queueFile) {
    foreach ($ln in (Get-Content -LiteralPath $queueFile -Encoding utf8)) {
      if ($ln -match '"status":"pending"') { $pending++ }
    }
  }
  $beat = [pscustomobject]@{
    ts = (Get-Date -Format 'yyyy-MM-dd HH:mm:ss')
    until = $untilDt.ToString('yyyy-MM-dd HH:mm')
    minutes_left = [int]($untilDt - (Get-Date)).TotalMinutes
    idle_minutes = $idleMin
    pending = $pending
    stalled = ($idleMin -ge $StallMinutes)
  }
  $beat | ConvertTo-Json -Compress | Set-Content -LiteralPath $beatFile -Encoding utf8
  if ($beat.stalled) {
    Add-Content -LiteralPath $stallFile -Value ("{0} STALL idle={1}min pending={2}" -f $beat.ts, $idleMin, $pending) -Encoding utf8
  }
  Start-Sleep -Seconds 60
}
Add-Content -LiteralPath $stallFile -Value ("{0} RUNNER EXIT until={1}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $untilDt.ToString('yyyy-MM-dd HH:mm')) -Encoding utf8
