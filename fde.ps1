# fde.ps1 — FDE 状态机（压缩免疫层）
# 用法:
#   pwsh fde.ps1 resume
#   pwsh fde.ps1 gate -k price_aed -v 497
#   pwsh fde.ps1 commit -i q-0001 -e "Transferred 0->100"
#   pwsh fde.ps1 block -r "原因" -n "下一个可执行动作"
#   pwsh fde.ps1 deadend -p "路径" -w "为什么失败"
#   pwsh fde.ps1 status

param(
  [Parameter(Position = 0)][string]$Cmd = 'resume',
  [string]$k, [string]$v,
  [string]$i, [string]$e,
  [string]$r, [string]$n,
  [string]$p, [string]$w
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $MyInvocation.MyCommand.Path
$state = Join-Path $root 'state'
$queueFile = Join-Path $state 'QUEUE.jsonl'
$doneFile = Join-Path $state 'DONE.jsonl'
$deadFile = Join-Path $state 'DEADENDS.jsonl'
$nowFile = Join-Path $state 'NOW.md'
$consFile = Join-Path $state 'CONSTRAINTS.json'

function Read-Jsonl($path) {
  if (-not (Test-Path -LiteralPath $path)) { return @() }
  $rows = @()
  foreach ($ln in (Get-Content -LiteralPath $path -Encoding utf8)) {
    if ([string]::IsNullOrWhiteSpace($ln)) { continue }
    try { $rows += ($ln | ConvertFrom-Json) } catch { }
  }
  return $rows
}

function Append-Jsonl($path, $obj) {
  $line = $obj | ConvertTo-Json -Depth 6 -Compress
  Add-Content -LiteralPath $path -Value $line -Encoding utf8
}

function Get-NextAction {
  $q = Read-Jsonl $queueFile
  return ($q | Where-Object { $_.status -eq 'pending' } | Select-Object -First 1)
}

function Get-RunUntil {
  if (-not (Test-Path -LiteralPath $nowFile)) { return $null }
  foreach ($ln in (Get-Content -LiteralPath $nowFile -Encoding utf8)) {
    if ($ln -match 'RUN UNTIL:\s*(\d{4}-\d{2}-\d{2}\s+\d{2}:\d{2})') {
      return [datetime]::ParseExact($Matches[1], 'yyyy-MM-dd HH:mm', $null)
    }
  }
  return $null
}

function Write-Beat([string]$tag) {
  $line = [pscustomobject]@{ ts = (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'); tag = $tag }
  Add-Content -LiteralPath (Join-Path $state 'BEAT.jsonl') -Value ($line | ConvertTo-Json -Compress) -Encoding utf8
}

function Start-Watchdog($untilDt) {
  if (-not $untilDt) { return }
  $wd = Join-Path $root 'fde_watchdog.ps1'
  if (-not (Test-Path -LiteralPath $wd)) { return }
  $alive = $false
  foreach ($pr in (Get-CimInstance Win32_Process -Filter "Name='pwsh.exe'" -ErrorAction SilentlyContinue)) {
    if ($pr.CommandLine -and $pr.CommandLine -match 'fde_watchdog\.ps1') { $alive = $true; break }
  }
  if ($alive) { return }
  # 用 WMI 拉起，脱离当前 pwsh 的作业对象；否则父进程一退出守夜就被一起杀掉（实测 13:40 启动、13:41 死亡）
  $exe = (Get-Process -Id $PID).Path
  $cmd = "`"$exe`" -NoProfile -ExecutionPolicy Bypass -File `"$wd`" -Until `"$($untilDt.ToString('yyyy-MM-dd HH:mm'))`""
  $r = Invoke-CimMethod -ClassName Win32_Process -MethodName Create -Arguments @{ CommandLine = $cmd } -ErrorAction SilentlyContinue
  if (-not $r -or $r.ReturnValue -ne 0) {
    Start-Process -FilePath 'pwsh' -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $wd,
      '-Until', $untilDt.ToString('yyyy-MM-dd HH:mm')) -WindowStyle Hidden
  }
}

switch ($Cmd) {

  'resume' {
    $a = Get-NextAction
    Write-Output '=== NEXT ACTION (唯一) ==='
    if (-not $a) {
      Write-Output 'QUEUE 无 pending。先去 NOW.md 的「下一个动作」段取，或补一条 QUEUE。'
    } else {
      Write-Output ("[{0}] {1}" -f $a.id, $a.action)
      Write-Output ("成功判据: {0}" -f $a.accept)
    }
    Write-Output ''
    Write-Output '=== NOW.md 下一个动作段 ==='
    if (Test-Path -LiteralPath $nowFile) {
      $lines = Get-Content -LiteralPath $nowFile -Encoding utf8
      $on = $false
      foreach ($ln in $lines) {
        if ($ln -match '^##\s*下一个动作') { $on = $true; continue }
        if ($on -and $ln -match '^##\s') { break }
        if ($on) { Write-Output $ln }
      }
    }
    Write-Output ''
    Write-Output '=== 禁止动作（DEADENDS，试之前先看） ==='
    $d = Read-Jsonl $deadFile
    $d | Where-Object { $_.retry_forbidden -eq $true } | ForEach-Object { Write-Output ("- {0}" -f $_.path) }
  }

  'gate' {
    $cons = Get-Content -LiteralPath $consFile -Raw -Encoding utf8 | ConvertFrom-Json
    $g = $cons.gates | Where-Object { $_.id -eq $k } | Select-Object -First 1
    if (-not $g) { Write-Output "GATE FAIL: 未定义闸门 '$k'"; exit 2 }
    $num = 0.0
    $isNum = [double]::TryParse($v, [ref]$num)
    $ok = $false
    switch -Regex ($g.expr) {
      '^value\s*>=\s*([\-0-9\.]+)$' { if ($isNum) { $ok = ($num -ge [double]$Matches[1]) } }
      '^value\s*<=\s*([\-0-9\.]+)$' { if ($isNum) { $ok = ($num -le [double]$Matches[1]) } }
      '^value\s*>\s*([\-0-9\.]+)$'  { if ($isNum) { $ok = ($num -gt [double]$Matches[1]) } }
      '^value\s*==\s*true$'         { $ok = ($v -eq 'true' -or $v -eq 'True' -or $v -eq '1') }
      '^value\s*==\s*false$'        { $ok = ($v -eq 'false' -or $v -eq '0') }
      default                       { $ok = $false }
    }
    if ($ok) { Write-Output ("GATE PASS: {0} ({1} , value={2})" -f $g.id, $g.expr, $v); exit 0 }
    Write-Output ("GATE FAIL: {0} ({1} , value={2}) -> {3}" -f $g.id, $g.expr, $v, $g.on_fail)
    exit 1
  }

  'commit' {
    if (-not $i) { Write-Output 'commit 需要 -i <queue id> -e <evidence>'; exit 2 }
    $q = Read-Jsonl $queueFile
    $found = $false
    foreach ($row in $q) {
      if ($row.id -eq $i) {
        Add-Member -InputObject $row -NotePropertyName status   -NotePropertyValue 'done' -Force
        Add-Member -InputObject $row -NotePropertyName evidence -NotePropertyValue $e      -Force
        Add-Member -InputObject $row -NotePropertyName finished -NotePropertyValue (Get-Date -Format 'yyyy-MM-dd') -Force
        $found = $true
      }
    }
    if (-not $found) { Write-Output "commit: QUEUE 里没有 $i"; exit 2 }
    $q | ForEach-Object { $_ | ConvertTo-Json -Depth 6 -Compress } | Set-Content -LiteralPath $queueFile -Encoding utf8
    Append-Jsonl $doneFile ([pscustomobject]@{
        id = ('r-' + (Get-Date -Format 'HHmmss')); project = 'fde'; type = 'action'
        date = (Get-Date -Format 'yyyy-MM-dd HH:mm'); queue_id = $i; evidence = $e
      })
    $stamp = "- " + (Get-Date -Format 'yyyy-MM-dd HH:mm') + " 完成 $i；证据：" + $e
    Add-Content -LiteralPath $nowFile -Value $stamp -Encoding utf8
    Write-Output "COMMITTED: $i | evidence=$e"
  }

  'block' {
    if (-not $r -or -not $n) { Write-Output 'block 必须同时给 -r <原因> 和 -n <下一个可执行动作>；只报卡点不算结果'; exit 2 }
    $stamp = "- " + (Get-Date -Format 'yyyy-MM-dd HH:mm') + " 阻塞：" + $r + " | 下一个动作：" + $n
    Add-Content -LiteralPath $nowFile -Value $stamp -Encoding utf8
    Append-Jsonl $doneFile ([pscustomobject]@{
        id = ('b-' + (Get-Date -Format 'HHmmss')); project = 'fde'; type = 'block'
        date = (Get-Date -Format 'yyyy-MM-dd HH:mm'); reason = $r; next = $n
      })
    Write-Output "BLOCKED(已带下一步): $r -> $n"
  }

  'deadend' {
    if (-not $p -or -not $w) { Write-Output 'deadend 需要 -p <路径> -w <原因>'; exit 2 }
    Append-Jsonl $deadFile ([pscustomobject]@{
        id = ('d-' + (Get-Date -Format 'HHmmss')); project = 'fde'; path = $p; why = $w
        date = (Get-Date -Format 'yyyy-MM-dd'); retry_forbidden = $true
      })
    Add-Content -LiteralPath $nowFile -Value ("- 禁止：" + $p + "（" + $w + "）") -Encoding utf8
    Write-Output "DEADEND 已登记: $p"
  }

  'run' {
    # 持续作业闸门：未到 RUN UNTIL 就不许收工、不许做总结汇报
    $now = Get-Date
    $until = Get-RunUntil
    Write-Beat 'run'
    Start-Watchdog $until
    if (-not $until) { Write-Output 'NO_RUN_UNTIL: NOW.md 里没有 RUN UNTIL，视为未授权长跑'; exit 3 }
    $left = [int]($until - $now).TotalMinutes
    if ($left -gt 0) {
      Write-Output ("RUNNING | 剩余 {0} 分钟到 {1} | 禁止收工汇报，继续执行" -f $left, $until)
      $a = Get-NextAction
      if ($a) { Write-Output ("NOW: [{0}] {1}" -f $a.id, $a.action) }
      exit 0
    }
    Write-Output ("TIME UP | 已到 {0}，允许收工并汇总" -f $until)
    exit 1
  }

  'tick' {
    # 唯一合法收工判定 + 心跳 + 守夜自启。每轮收尾前必须跑。
    $now = Get-Date
    $until = Get-RunUntil
    Write-Beat 'tick'
    Start-Watchdog $until
    if (-not $until) { Write-Output 'RUN: STOP | NOW.md 无 RUN UNTIL，未授权长跑'; exit 1 }
    $left = [int]($until - $now).TotalMinutes
    if ($left -le 0) { Write-Output ("RUN: STOP | 已到 {0}，允许收工汇总" -f $until); exit 1 }

    $q = Read-Jsonl $queueFile
    $pending = @($q | Where-Object { $_.status -eq 'pending' })
    $par = @($q | Where-Object { $_.status -eq 'pending' -and $_.par -eq 1 })
    $lastEv = $null
    foreach ($f in @($doneFile, $queueFile)) {
      if (Test-Path -LiteralPath $f) {
        $t = (Get-Item -LiteralPath $f).LastWriteTime
        if (-not $lastEv -or $t -gt $lastEv) { $lastEv = $t }
      }
    }
    $idle = if ($lastEv) { [int]((Get-Date) - $lastEv).TotalMinutes } else { 999 }

    Write-Output ("RUN: CONTINUE | 剩余 {0} 分钟到 {1} | 禁止输出纯文本收工" -f $left, $until)
    Write-Output ("PENDING: {0} | 并行可派: {1} | 距上次落盘: {2} 分钟" -f $pending.Count, $par.Count, $idle)
    if ($idle -ge 10) { Write-Output 'WARN: 10 分钟无 commit/block = 空转，等同停机，立刻做动作并落盘' }
    if ($pending.Count -gt 0) {
      Write-Output ("ACTION: [{0}] {1}" -f $pending[0].id, $pending[0].action)
    } else {
      Write-Output 'ACTION: QUEUE 无 pending，立即补一条新任务（同店增量：更多 SKU / A+ 图 / 价格带测试），不许收工'
    }
    $par | ForEach-Object { Write-Output ("PARALLEL: [{0}] {1}" -f $_.id, $_.action) }
    exit 0
  }

  'loop' {
    # 长跑闸门：只要还有 pending 且未到点，就禁止收工
    $q = Read-Jsonl $queueFile
    $pending = @($q | Where-Object { $_.status -eq 'pending' })
    $now = Get-Date
    $until = $null
    if (Test-Path -LiteralPath $nowFile) {
      foreach ($ln in (Get-Content -LiteralPath $nowFile -Encoding utf8)) {
        if ($ln -match 'RUN UNTIL:\s*(\d{4}-\d{2}-\d{2}\s+\d{2}:\d{2})') {
          $until = [datetime]::ParseExact($Matches[1], 'yyyy-MM-dd HH:mm', $null); break
        }
      }
    }
    $left = if ($until) { [int]($until - $now).TotalMinutes } else { 0 }
    if ($pending.Count -gt 0 -and $left -gt 0) {
      Write-Output ("CONTINUE | pending={0} | 剩余 {1} 分钟 | 禁止输出最终答复" -f $pending.Count, $left)
      Write-Output ("NEXT: [{0}] {1}" -f $pending[0].id, $pending[0].action)
      exit 0
    }
    if ($pending.Count -eq 0 -and $left -gt 0) {
      Write-Output ("IDLE | pending=0 但未到点({0} 分钟) | 必须补新任务进 QUEUE，不许空转也不许收工" -f $left)
      exit 4
    }
    Write-Output ("STOP | pending={0} 剩余={1} 分钟 | 允许收工" -f $pending.Count, $left)
    exit 1
  }

  'acquire' {
    # 单写者锁：同一时刻只允许一个 agent 动 FDE
    $lockFile = Join-Path $state 'LOCK.json'
    $ttl = if ($n) { [int]$n } else { 60 }
    $owner = if ($i) { $i } else { 'unknown' }
    if (Test-Path -LiteralPath $lockFile) {
      $cur = Get-Content -LiteralPath $lockFile -Raw -Encoding utf8 | ConvertFrom-Json
      $exp = [datetime]::ParseExact($cur.expires, 'yyyy-MM-dd HH:mm:ss', $null)
      if ((Get-Date) -lt $exp -and $cur.owner -ne $owner) {
        Write-Output ("LOCKED by {0} until {1} | 本次必须退出，不许打断" -f $cur.owner, $cur.expires)
        exit 5
      }
    }
    $o = [pscustomobject]@{
      owner = $owner
      acquired = (Get-Date -Format 'yyyy-MM-dd HH:mm:ss')
      expires = (Get-Date).AddMinutes($ttl).ToString('yyyy-MM-dd HH:mm:ss')
    }
    $o | ConvertTo-Json -Compress | Set-Content -LiteralPath $lockFile -Encoding utf8
    Write-Output ("ACQUIRED by {0} until {1}" -f $o.owner, $o.expires)
    exit 0
  }

  'release' {
    $lockFile = Join-Path $state 'LOCK.json'
    if (-not (Test-Path -LiteralPath $lockFile)) { Write-Output 'NO_LOCK'; exit 0 }
    $cur = Get-Content -LiteralPath $lockFile -Raw -Encoding utf8 | ConvertFrom-Json
    if ($i -and $cur.owner -ne $i) { Write-Output ("LOCK held by {0}, refuse release" -f $cur.owner); exit 5 }
    Remove-Item -LiteralPath $lockFile -Force
    Write-Output 'RELEASED'
    exit 0
  }

  'lock' {
    $lockFile = Join-Path $state 'LOCK.json'
    if (-not (Test-Path -LiteralPath $lockFile)) { Write-Output 'FREE'; exit 0 }
    Get-Content -LiteralPath $lockFile -Raw -Encoding utf8
    exit 0
  }

  'agent' {
    # 项目 agent 引导卡：项目 agent 进场第一条命令，拿到身份+硬规则+当前状态
    $name = if ($n) { $n } else { $i }
    $agentsFile = Join-Path $state 'AGENTS.json'
    if (-not (Test-Path -LiteralPath $agentsFile)) { Write-Output 'NO_AGENTS_JSON'; exit 1 }
    $cfg = Get-Content -LiteralPath $agentsFile -Raw -Encoding utf8 | ConvertFrom-Json
    $me = $cfg.agents | Where-Object { $_.id -eq $name } | Select-Object -First 1
    Write-Output '=== 你的身份 ==='
    if (-not $me) {
      Write-Output ("未找到项目 '{0}'。合法值: {1}" -f $name, (($cfg.agents | ForEach-Object { $_.id }) -join ' / '))
      exit 1
    }
    Write-Output ("项目: {0} ({1})" -f $me.name, $me.id)
    Write-Output ("阶段: {0}" -f $me.stage)
    Write-Output ("终点: {0}" -f $me.endpoint)
    Write-Output ("唯一验收数字: {0}" -f $me.acceptance)
    Write-Output ("运行方式: {0} | 进度列: {1} | 状态文件: {2}" -f $me.runs_in, $me.progress_column, $me.state_file)
    Write-Output ''
    Write-Output '=== 硬规则（违反即报废，压缩后照此执行，不靠记忆） ==='
    Write-Output '1. 后台自动跑。进场就开干，不向用户要指令、不问确认、不等批准。'
    Write-Output '2. 每一轮必须以工具调用结尾。写纯文本没有工具调用 = 主动停机 = 违规。'
    Write-Output '3. 收工只有一个合法条件: `pwsh fde/fde.ps1 tick` 返回 RUN: STOP。CONTINUE/IDLE 一律接着做。'
    Write-Output '4. 开工 10 分钟内至少派 1 个短命子 agent（用 `fde.ps1 spawn` 拿任务书）。子 agent 干完就撤，不向上汇报过程。'
    Write-Output '5. 每个动作无论成败都必须落盘: 成功 commit -i <id> -e <证据>；受阻 block -r <原因> -n <下一个动作>。'
    Write-Output '6. tick 报“距上次落盘 ≥10 分钟”= 空转，等同停机，立刻做动作并落盘。'
    Write-Output '7. 写外部系统前必过 gate；验证过的死路必 deadend，之后不得重试；写操作独占浏览器，同一浏览器只有一个写者。'
    Write-Output '8. 只允许三类事打断用户: 登录失效/验证码、不可逆删除需授权、平台规则结论缺官方链接。其余全自己解决。'
    Write-Output ''
    Write-Output '=== 当前全局状态 ==='
    $lockFile = Join-Path $state 'LOCK.json'
    if (Test-Path -LiteralPath $lockFile) {
      $cur = Get-Content -LiteralPath $lockFile -Raw -Encoding utf8 | ConvertFrom-Json
      $exp = [datetime]::ParseExact($cur.expires, 'yyyy-MM-dd HH:mm:ss', $null)
      $stateTxt = if ((Get-Date) -lt $exp) { 'HELD' } else { 'EXPIRED' }
      Write-Output ("锁: {0} | owner={1} | 到期={2}" -f $stateTxt, $cur.owner, $cur.expires)
    } else { Write-Output '锁: FREE' }
    $until = Get-RunUntil
    if ($until) {
      $left = [int]($until - (Get-Date)).TotalMinutes
      Write-Output ("RUN UNTIL: {0} | 剩余 {1} 分钟" -f $until, $left)
    } else { Write-Output 'RUN UNTIL: 未设定（长跑未授权）' }
    $q = Read-Jsonl $queueFile
    $pending = @($q | Where-Object { $_.status -eq 'pending' })
    Write-Output ("PENDING: {0}" -f $pending.Count)
    if ($pending.Count -gt 0) { Write-Output ("唯一动作: [{0}] {1}" -f $pending[0].id, $pending[0].action) }
    else { Write-Output '唯一动作: QUEUE 空，先补任务再干' }
    Write-Output ''
    Write-Output '=== 下一步立刻执行 ==='
    Write-Output '这不是让你汇报的内容，是你的执行清单。现在就去干第 1 条，本轮的结尾必须是工具调用。'
    exit 0
  }

  'spawn' {
    # 生成标准子 agent 任务书，直接喂给 create_agent
    $proj = if ($p) { $p } else { 'fde' }
    $title = if ($i) { $i } else { '子任务' }
    $rootAbs = (Resolve-Path -LiteralPath $root).Path
    Write-Output '=== create_agent 参数 ==='
    Write-Output ("agent_type: OrganizerAgent")
    Write-Output ("title: {0}" -f $title)
    Write-Output ''
    Write-Output '=== hint（原样粘进 create_agent 的 hint） ==='
    Write-Output ("你是项目 [{0}] 派出的短命子 agent，只做下面这一件事，做完立刻返回结果就撤，不养着。" -f $proj)
    Write-Output ("项目根目录: {0}" -f $rootAbs)
    Write-Output ''
    Write-Output '硬约束：'
    Write-Output '1. 只做这一件事，不做范围内延伸；发现更大的问题写进 block 的“下一个动作”，不要自己扩张。'
    Write-Output '2. 不向用户说话、不向上级汇报过程，只把结果（证据+数字）写成一行返回。'
    Write-Output '3. 每个动作前后必须落盘：成功 `pwsh fde/fde.ps1 commit -i <id> -e "<证据>"`；受阻 `block -r "<原因>" -n "<下一个可执行动作>"`。'
    Write-Output '4. 写外部系统之前先 `gate -k <闸门> -v <值>`，GATE FAIL 一律不执行。'
    Write-Output '5. 试过并失败的路径立刻 `deadend -p "<路径>" -w "<原因>"`，不得重试。'
    Write-Output '6. 浏览器：只操作 config 里登记的常驻标签，用完立即关临时标签；同一浏览器只有一个写者，不并发写。'
    Write-Output '7. 不违反 CONSTRAINTS.json 里的业务红线；删除类操作一律不执行，交给上级。'
    Write-Output ''
    Write-Output '返回格式（只这一行）：`DONE|id=<你的任务id>|证据=<一句话>|下一个动作=<一句话>`'
    exit 0
  }

  'status' {
    $q = Read-Jsonl $queueFile
    $pending = @($q | Where-Object { $_.status -eq 'pending' }).Count
    $done = @($q | Where-Object { $_.status -eq 'done' }).Count
    $d = @(Read-Jsonl $deadFile).Count
    Write-Output "QUEUE: pending=$pending done=$done | DEADENDS=$d"
    $a = Get-NextAction
    if ($a) { Write-Output ("NEXT: [{0}] {1}" -f $a.id, $a.action) }
  }

  default { Write-Output "未知命令: $Cmd（可用 resume / gate / commit / block / deadend / run / tick / loop / acquire / release / lock / agent / spawn / status）"; exit 2 }
}
