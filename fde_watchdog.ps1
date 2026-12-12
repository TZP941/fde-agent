# fde_watchdog.ps1 — 外部守夜（客观证据层，与对话进程无关）
# 作用：
#   1) 每 60 秒写 state/heartbeat.json（墙钟仍在跑的证据）
#   2) 追踪两路心跳：state/BEAT.jsonl（模型侧 tick/commit）与 DONE/QUEUE 的落盘时间
#   3) 断流 >StallMinutes 就写 STALL.log + NEEDS_WAKE.txt（含"下一个动作"），供上层 agent 叫醒时直接接上
#   4) 到 RUN UNTIL 自动退出
# 用法：pwsh fde_watchdog.ps1 [-Until "2026-12-07 14:00"] [-StallMinutes 8]
# 说明：它不驱动 LLM，只负责让"到底干没干活 / 断在哪一分钟"可被审计，并留下叫醒指令。

param(
  [string]$Until = "",
  [int]$StallMinutes = 8
)

$ErrorActionPreference = 'SilentlyContinue'
$root = Split-Path -Parent $MyInvocation.MyCommand.Path
$state = Join-Path $root 'state'
$beatFile = Join-Path $state 'heartbeat.json'
$modelBeat = Join-Path $state 'BEAT.jsonl'
$stallLog = Join-Path $state 'STALL.log'
$wakeFile = Join-Path $state 'NEEDS_WAKE.txt'
$doneFile = Join-Path $state 'DONE.jsonl'
$queueFile = Join-Path $state 'QUEUE.jsonl'
$nowFile = Join-Path $state 'NOW.md'
$lockFile = Join-Path $state 'watchdog.lock'

# 单实例锁
if (Test-Path -LiteralPath $lockFile) {
  $oldPid = (Get-Content -LiteralPath $lockFile -Raw).Trim()
  if ($oldPid -and (Get-Process -Id $oldPid -ErrorAction SilentlyContinue)) { exit 0 }
}
Set-Content -LiteralPath $lockFile -Value $PID -Encoding utf8

if ($Until) {
  $untilDt = [datetime]::ParseExact($Until, 'yyyy-MM-dd HH:mm', $null)
} else {
  $untilDt = $null
  if (Test-Path -LiteralPath $nowFile) {
    foreach ($ln in (Get-Content -LiteralPath $nowFile -Encoding utf8)) {
      if ($ln -match 'RUN UNTIL:\s*(\d{4}-\d{2}-\d{2}\s+\d{2}:\d{2})') {
        $untilDt = [datetime]::ParseExact($Matches[1], 'yyyy-MM-dd HH:mm', $null); break
      }
    }
  }
  if (-not $untilDt) { $untilDt = (Get-Date).AddHours(1) }
}

while ((Get-Date) -lt $untilDt) {
  $stamps = @()
  foreach ($f in @($doneFile, $queueFile)) {
    if (Test-Path -LiteralPath $f) { $stamps += (Get-Item -LiteralPath $f).LastWriteTime }
  }
  if (Test-Path -LiteralPath $modelBeat) { $stamps += (Get-Item -LiteralPath $modelBeat).LastWriteTime }
  $lastWrite = ($stamps | Measure-Object -Maximum).Maximum
  $idleMin = if ($lastWrite) { [int]((Get-Date) - $lastWrite).TotalMinutes } else { 999 }

  $pending = 0; $nextAction = ''
  if (Test-Path -LiteralPath $queueFile) {
    foreach ($ln in (Get-Content -LiteralPath $queueFile -Encoding utf8)) {
      if ($ln -match '"status":"pending"') {
        $pending++
        if (-not $nextAction) {
          try { $nextAction = ($ln | ConvertFrom-Json).action } catch { }
        }
      }
    }
  }

  $beat = [pscustomobject]@{
    ts            = (Get-Date -Format 'yyyy-MM-dd HH:mm:ss')
    until         = $untilDt.ToString('yyyy-MM-dd HH:mm')
    minutes_left  = [int]($untilDt - (Get-Date)).TotalMinutes
    idle_minutes  = $idleMin
    pending       = $pending
    stalled       = ($idleMin -ge $StallMinutes)
  }
  $beat | ConvertTo-Json -Compress | Set-Content -LiteralPath $beatFile -Encoding utf8

  if ($beat.stalled) {
    Add-Content -LiteralPath $stallLog -Value ("{0} STALL idle={1}min pending={2} last={3}" -f $beat.ts, $idleMin, $pending, $(if ($lastWrite) { $lastWrite.ToString('HH:mm:ss') } else { 'none' })) -Encoding utf8
    $wake = @(
      "WAKE AT $($beat.ts)  —— 执行侧已断流 $idleMin 分钟，RUN UNTIL $($untilDt.ToString('yyyy-MM-dd HH:mm')) 还没到。",
      "下一个动作：$(if ($nextAction) { $nextAction } else { 'QUEUE 无 pending，先补任务再开工' })",
      "接续命令：pwsh fde/fde.ps1 tick"
    ) -join "`r`n"
    Set-Content -LiteralPath $wakeFile -Value $wake -Encoding utf8
  } elseif (Test-Path -LiteralPath $wakeFile) {
    Remove-Item -LiteralPath $wakeFile -Force
  }

  Start-Sleep -Seconds 60
}

Add-Content -LiteralPath $stallLog -Value ("{0} WATCHDOG EXIT until={1}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $untilDt.ToString('yyyy-MM-dd HH:mm')) -Encoding utf8
Remove-Item -LiteralPath $lockFile -Force
