# open_store.ps1 — 按 config 拉起一个带 CDP 端口的浏览器实例
# 用法: pwsh ./open_store.ps1 -Store 1
# 配置: config/stores.local.json（不存在则回退 stores.example.json）
# 要点: 每个店独立 user-data-dir + 独立端口，登录态互不覆盖。
#       端口起来后要等 8–12 秒才监听，立即探测会假失败。

param(
  [Parameter(Mandatory = $true)][string]$Store
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $MyInvocation.MyCommand.Path
$local = Join-Path $root 'config/stores.local.json'
$example = Join-Path $root 'config/stores.example.json'
$cfgPath = if (Test-Path -LiteralPath $local) { $local } else { $example }
$cfg = Get-Content -LiteralPath $cfgPath -Raw -Encoding utf8 | ConvertFrom-Json

$s = $cfg.stores | Where-Object { [string]$_.id -eq [string]$Store } | Select-Object -First 1
if (-not $s) {
  $ids = ($cfg.stores | ForEach-Object { $_.id }) -join ' / '
  Write-Output "未找到 store '$Store'。可用: $ids（配置: $cfgPath）"
  exit 2
}

$chrome = if ($cfg.chrome_path) { $cfg.chrome_path } else { 'C:\Program Files\Google\Chrome\Application\chrome.exe' }
if (-not (Test-Path -LiteralPath $chrome)) {
  Write-Output "找不到 Chrome: $chrome（在 config 里改 chrome_path）"
  exit 2
}

$port = [int]$s.port
$profile = [string]$s.profile
$url = [string]$s.url

function Test-Port([int]$p) {
  try { $null = Invoke-RestMethod -Uri "http://127.0.0.1:$p/json/version" -TimeoutSec 2; return $true } catch { return $false }
}

if (Test-Port $port) {
  Write-Output "STORE$Store 已在端口 $port 运行"
  exit 0
}

Start-Process -FilePath $chrome -ArgumentList "--remote-debugging-port=$port", "--user-data-dir=$profile", "--no-first-run", "--no-default-browser-check", "--new-window", $url

# 冷启动到监听通常 8–12 秒；这里最多等 20 秒
for ($i = 0; $i -lt 20; $i++) {
  Start-Sleep -Seconds 1
  if (Test-Port $port) {
    Write-Output "STORE$Store 已启动 | profile=$profile port=$port"
    exit 0
  }
}

Write-Output "STORE$Store 启动后 20 秒仍未监听端口 $port"
exit 1
