# prepublish-scan.ps1 — 发布前敏感信息扫描
# 用法: pwsh ./tools/prepublish-scan.ps1 [-Path <repo>]
# 命中任意一条即 exit 1。宁可误报，不可漏报。

param(
  [string]$Path = ''
)

$ErrorActionPreference = 'Stop'
$root = if ($Path) { (Resolve-Path -LiteralPath $Path).Path } else { Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path) }

$patterns = @(
  @{ Name = '店铺/项目号 PRJ';   Regex = 'PRJ\d{6}' },
  @{ Name = '店铺码 STR';        Regex = 'STR\d{6}-[A-Z]{3}' },
  @{ Name = '广告账户 ADV';      Regex = 'ADV_[A-Z0-9]{8,}' },
  @{ Name = '仓库号 W...CN';     Regex = '\bW\d{11}CN\b' },
  @{ Name = '法体/执照号';        Regex = '\bLE[A-Z0-9]{9,}\b' },
  @{ Name = '邮箱';               Regex = '[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}' },
  @{ Name = '中国手机号';         Regex = '(?<!\d)1[3-9]\d{9}(?!\d)' },
  @{ Name = 'Windows 用户路径';   Regex = '[A-Za-z]:\\Users\\[^\\\s]+' },
  @{ Name = '平台商品链接';       Regex = '(detail\.1688\.com|item\.taobao\.com|noon\.com/[a-z-]+/[^\s"'']+)' },
  @{ Name = 'OpenAI Key';         Regex = 'sk-[A-Za-z0-9]{20,}' },
  @{ Name = 'GitHub Token';       Regex = '(ghp_|github_pat_)[A-Za-z0-9_]{20,}' },
  @{ Name = 'AWS Key';            Regex = 'AKIA[0-9A-Z]{16}' },
  @{ Name = '私钥块';             Regex = 'BEGIN (RSA |EC |OPENSSH )?PRIVATE KEY' }
)

$skipDirs = @('.git', 'node_modules', '.vscode', '.idea')
$skipExt = @('.png', '.jpg', '.jpeg', '.gif', '.webp', '.zip', '.exe', '.dll', '.pdf', '.psd', '.ico')
$selfName = 'prepublish-scan.ps1'

$files = Get-ChildItem -LiteralPath $root -Recurse -File -ErrorAction SilentlyContinue | Where-Object {
  $rel = $_.FullName.Substring($root.Length).TrimStart('\')
  $skip = $false
  foreach ($d in $skipDirs) { if ($rel -split '\\' -contains $d) { $skip = $true } }
  if ($skipExt -contains $_.Extension.ToLower()) { $skip = $true }
  if ($_.Name -eq $selfName) { $skip = $true }
  if ($_.Length -gt 2MB) { $skip = $true }
  -not $skip
}

# 文件名级红线
$badNames = @('Cookies', 'Login Data', 'Web Data', 'Local State', 'heartbeat.json', 'LOCK.json')
$nameHits = $files | Where-Object { $badNames -contains $_.Name }

$hits = @()
foreach ($f in $files) {
  $text = Get-Content -LiteralPath $f.FullName -Raw -Encoding utf8 -ErrorAction SilentlyContinue
  if (-not $text) { continue }
  foreach ($p in $patterns) {
    if ($text -match $p.Regex) {
      $hits += [pscustomobject]@{
        Type = $p.Name
        File = $f.FullName.Substring($root.Length).TrimStart('\')
      }
    }
  }
}

if ($nameHits) {
  Write-Output '=== 文件名红线（凭据/运行态）==='
  $nameHits | ForEach-Object { Write-Output ("  " + $_.FullName.Substring($root.Length).TrimStart('\')) }
}

if ($hits.Count -eq 0 -and -not $nameHits) {
  Write-Output "CLEAN: $($files.Count) 个文件，未命中敏感模式。"
  exit 0
}

Write-Output ''
Write-Output '=== 内容命中 ==='
$hits | Sort-Object File, Type | Group-Object File | ForEach-Object {
  Write-Output ("  {0}" -f $_.Name)
  $_.Group | ForEach-Object { Write-Output ("    - {0}" -f $_.Type) }
}

Write-Output ''
Write-Output ("BLOCKED: {0} 个文件需要处理后再发布。" -f (($hits.File + $nameHits.FullName) | Select-Object -Unique).Count)
exit 1
