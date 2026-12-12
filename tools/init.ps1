# init.ps1 — 把示例模板落成真实运行文件（已存在则跳过，不覆盖）
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path)
Set-Location $root

$pairs = @(
  @{ From = 'state/AGENTS.example.json';      To = 'state/AGENTS.json' },
  @{ From = 'state/CONSTRAINTS.example.json'; To = 'state/CONSTRAINTS.json' },
  @{ From = 'state/NOW.example.md';           To = 'state/NOW.md' },
  @{ From = 'state/QUEUE.example.jsonl';      To = 'state/QUEUE.jsonl' },
  @{ From = 'state/DEADENDS.example.jsonl';   To = 'state/DEADENDS.jsonl' },
  @{ From = 'state/DONE.example.jsonl';       To = 'state/DONE.jsonl' },
  @{ From = 'config/stores.example.json';     To = 'config/stores.local.json' }
)

foreach ($p in $pairs) {
  if (Test-Path -LiteralPath $p.To) {
    Write-Output ("SKIP  {0}（已存在）" -f $p.To)
  } else {
    Copy-Item -LiteralPath $p.From -Destination $p.To
    Write-Output ("CREATE {0}" -f $p.To)
  }
}

Write-Output ''
Write-Output '下一步：编辑 state/NOW.md 写 RUN UNTIL，编辑 state/CONSTRAINTS.json 定义闸门，然后 pwsh ./fde.ps1 status'
