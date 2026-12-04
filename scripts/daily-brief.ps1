<#
  daily-brief.ps1 - 每日信息早报生成器（通用版）
  抓取一组 RSS / 列表页 -> 与上次快照做增量对比 -> 渲染 HTML -> Edge 无头打印成 PDF -> 可选 SMTP 推送
  依赖：Windows PowerShell 5.1+、Microsoft Edge（用于 HTML->PDF）。无需第三方模块。
#>
[CmdletBinding()]
param(
  [string]$Config  = (Join-Path $PSScriptRoot '..\config.json'),
  [string]$OutRoot = '',
  [switch]$DryRun,      # 生成 PDF 但忽略上次快照（视为首次运行）
  [switch]$NoMail,      # 只生成，不发信
  [switch]$MailOnly     # 不发信以外的事都不做：把当天已有 PDF 补发一次
)

$ErrorActionPreference = 'Stop'
$ProgressPreference    = 'SilentlyContinue'
try { [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12 } catch {}

# ---------- 基础工具 ----------
function Log($msg) { Write-Host ("[{0}] {1}" -f (Get-Date -Format 'HH:mm:ss'), $msg) }
function U8 { param($p) [System.IO.File]::ReadAllText($p, [System.Text.Encoding]::UTF8) }
function Clean([string]$s) {
  if (-not $s) { return '' }
  $s = $s -replace '<script[\s\S]*?</script>', '' -replace '<style[\s\S]*?</style>', ''
  $s = $s -replace '<[^>]+>', ' '
  $s = [regex]::Replace($s, '&#(\d+);', { param($mm) [string][char][int]$mm.Groups[1].Value })
  $s = $s -replace '&nbsp;', ' ' -replace '&amp;', '&' -replace '&lt;', '<' -replace '&gt;', '>' -replace '&quot;', '"' -replace '&#39;', "'"
  return ($s -replace '\s+', ' ').Trim()
}
function Cut([string]$s, [int]$n) { if (-not $s) { return '' }; if ($s.Length -le $n) { return $s }; return $s.Substring(0, $n) + '…' }
function Esc([string]$s) { if (-not $s) { return '' }; return ($s -replace '&', '&amp;' -replace '<', '&lt;' -replace '>', '&gt;' -replace '"', '&quot;') }

function Invoke-Http([string]$url, [int]$timeout = 20) {
  $req = [System.Net.WebRequest]::Create($url)
  $req.Timeout = $timeout * 1000
  $req.ReadWriteTimeout = $timeout * 1000
  $req.UserAgent = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) DailyBrief/1.0'
  $req.Accept = '*/*'
  $resp = $req.GetResponse()
  try {
    $sr = New-Object System.IO.StreamReader($resp.GetResponseStream(), [System.Text.Encoding]::UTF8)
    return $sr.ReadToEnd()
  } finally { $resp.Close() }
}

# ---------- 配置 ----------
if (-not (Test-Path $Config)) { throw "找不到配置文件: $Config" }
$cfg = (U8 $Config) | ConvertFrom-Json

$today   = Get-Date -Format 'yyyy-MM-dd'
$outDir  = if ($OutRoot) { $OutRoot } elseif ($cfg.outputDir) { [Environment]::ExpandEnvironmentVariables($cfg.outputDir) } else { Join-Path $PSScriptRoot '..\output' }
$stateDir = Join-Path $outDir 'state'
$logDir   = Join-Path $outDir 'logs'
foreach ($d in @($outDir, $stateDir, $logDir)) { if (-not (Test-Path $d)) { New-Item -ItemType Directory -Path $d -Force | Out-Null } }
$stateFile = Join-Path $stateDir 'last_seen.json'
$htmlPath  = Join-Path $outDir  ("{0}.html" -f $today)
$pdfPath   = Join-Path $outDir  ("{0}.pdf"  -f $today)
$title     = if ($cfg.title) { [string]$cfg.title } else { '每日信息早报' }
$maxItems  = if ($cfg.maxItemsPerSource) { [int]$cfg.maxItemsPerSource } else { 5 }

# ---------- 抓取 ----------
$allItems = New-Object System.Collections.ArrayList

function Add-Item($src, $t, $u) {
  if (-not $t) { return }
  $t = Clean $t
  if ($t.Length -lt 4) { return }
  if ($t -match '^首页$|^更多$|^English$|^https?:|^登录$|^注册$') { return }
  [void]$allItems.Add([pscustomobject]@{ src = $src; title = $t; url = $u })
}

foreach ($s in $cfg.rss) {
  try {
    $x = Invoke-Http $s.url
    $items = [regex]::Matches($x, '(?s)<item>(.*?)</item>')
    if ($items.Count -eq 0) { $items = [regex]::Matches($x, '(?s)<entry>(.*?)</entry>') }
    $n = 0
    foreach ($m in $items) {
      if ($n -ge $maxItems) { break }
      $blk = $m.Groups[1].Value
      $ti = [regex]::Match($blk, '(?s)<title[^>]*>(.*?)</title>').Groups[1].Value
      $ln = [regex]::Match($blk, '(?s)<link[^>]*href="([^"]+)"').Groups[1].Value
      if (-not $ln) { $ln = [regex]::Match($blk, '(?s)<link>(.*?)</link>').Groups[1].Value }
      $ti = Clean $ti
      if ($s.exclude -and $ti -match $s.exclude) { continue }
      Add-Item $s.name $ti $ln.Trim()
      $n++
    }
    Log ("RSS {0} -> {1} 条" -f $s.name, $n)
  } catch { Log ("RSS 抓取失败 {0}: {1}" -f $s.name, $_.Exception.Message) }
}

foreach ($p in $cfg.pages) {
  try {
    $h = Invoke-Http $p.url
    $anchors = [regex]::Matches($h, '(?s)<a[^>]+href="([^"]+)"[^>]*>(.*?)</a>')
    $n = 0
    foreach ($a in $anchors) {
      if ($n -ge $maxItems) { break }
      $href = $a.Groups[1].Value; $txt = Clean $a.Groups[2].Value
      if ($txt.Length -lt 8) { continue }
      if ($p.include -and ($href -notmatch $p.include)) { continue }
      if ($p.exclude -and $txt -match $p.exclude) { continue }
      if ($href -notmatch '^https?://') { $href = ([uri]::new([uri]$p.url, $href)).AbsoluteUri }
      Add-Item $p.name $txt $href
      $n++
    }
    Log ("页面 {0} -> {1} 条" -f $p.name, $n)
  } catch { Log ("页面抓取失败 {0}: {1}" -f $p.name, $_.Exception.Message) }
}

# ---------- 增量去重 ----------
$seen = @{}
if ((Test-Path $stateFile) -and -not $DryRun) {
  try { (Get-Content $stateFile -Raw | ConvertFrom-Json).PSObject.Properties | ForEach-Object { $seen[$_.Name] = 1 } } catch {}
}
$newIds = @{}
$fresh  = New-Object System.Collections.ArrayList
foreach ($it in $allItems) {
  $id = ($it.title -replace '\s', '')
  if ($id.Length -gt 60) { $id = $id.Substring(0, 60) }
  $newIds[$id] = 1
  if (-not $seen.ContainsKey($id)) { [void]$fresh.Add($it) }
}
$merged = @{}; foreach ($k in $newIds.Keys) { $merged[$k] = (Get-Date -Format 'yyyy-MM-dd') }
foreach ($k in $seen.Keys) { if (-not $merged.ContainsKey($k)) { $merged[$k] = 'kept' } }
if (-not $MailOnly) { ($merged | ConvertTo-Json) | Set-Content $stateFile -Encoding UTF8 }
Log ("抓取 {0} 条，新增 {1} 条" -f $allItems.Count, $fresh.Count)

# ---------- 解读规则 ----------
function Interpret([string]$t) {
  $rules = $cfg.interests
  if ($rules) {
    foreach ($r in $rules) {
      if ($t -match $r.patterns) {
        return [pscustomobject]@{ level = [string]$r.level; what = [string]$r.what; why = [string]$r.why; todo = [string]$r.todo }
      }
    }
  }
  return [pscustomobject]@{ level = 'P3'; what = '一条普通更新，先记一笔。'; why = '暂时不影响今天要做的事。'; todo = '归档即可。' }
}

function Tag-Tech([string]$t, [string]$src) {
  $tags = $cfg.techTags
  if ($tags) {
    foreach ($g in $tags) {
      if ($t -match $g.patterns) { return @([string]$g.label, [string]$g.note) }
    }
  }
  return @('综合科技', '记录备查，遇到好钩子再展开。')
}

# ---------- 渲染 ----------
$sb = New-Object System.Text.StringBuilder
function W($s) { [void]$sb.AppendLine($s) }

$css = @"
@page { size: A4; margin: 12mm 13mm; }
* { box-sizing: border-box; }
body { font-family: "Microsoft YaHei","Segoe UI",sans-serif; font-size: 9.1pt; color:#1a1a1a; line-height:1.55; }
h1 { font-size: 15pt; margin: 0 0 2pt; color:#0b3d67; }
.meta { font-size: 8pt; color:#777; margin-bottom: 8pt; border-bottom:1px solid #d8e2ec; padding-bottom:5pt; }
h2 { font-size: 10.5pt; margin: 11pt 0 5pt; padding-left:7pt; border-left:3px solid #1f6fb2; color:#0b3d67; }
h2.brk { page-break-before: always; }
p { margin: 2pt 0; }
a { color:#12559b; text-decoration:none; }
table { width:100%; border-collapse:collapse; margin:3pt 0 6pt; font-size:8.5pt; }
td { border-bottom:1px solid #e6edf4; padding:3.5pt 4pt; vertical-align:top; }
td.k { width:58pt; color:#666; white-space:nowrap; }
.tag { display:inline-block; background:#eaf3fb; color:#12559b; border-radius:3px; padding:1pt 5pt; font-size:7.5pt; }
.lv-P0 { background:#fdecec; color:#b3261e; }
.lv-P1 { background:#fff4e5; color:#a35c00; }
.lv-P2 { background:#eef7ea; color:#2e6b23; }
.lv-P3 { background:#f1f1f1; color:#666; }
.foot { margin-top:9pt; font-size:7.5pt; color:#888; border-top:1px solid #e6edf4; padding-top:5pt; }
.plain { color:#444; }
"@

W '<!DOCTYPE html><html lang="zh-CN"><head><meta charset="utf-8">'
W ("<title>{0}</title><style>{1}</style></head><body>" -f (Esc $title), $css)
W ("<h1>{0}</h1>" -f (Esc $title))
W ("<div class='meta'>{0} · 生成时间 {1} · 来源 {2} · 共新增 {3} 条</div>" -f $today, (Get-Date -Format 'yyyy-MM-dd HH:mm'), (Esc (($cfg.rss + $cfg.pages | ForEach-Object { $_.name }) -join '、')), $fresh.Count)

# 一、重点信息（按规则命中）
$key = @($fresh | Where-Object { (Interpret $_.title).level -ne 'P3' })
W '<h2>一、值得先看的</h2>'
if ($key.Count -eq 0) { W '<p class="plain">今天没有命中重点规则的条目。</p>' }
else {
  W '<table>'
  foreach ($it in ($key | Select-Object -First 14)) {
    $r = Interpret $it.title
    W ("<tr><td class='k'><span class='tag lv-{0}'>{0}</span></td><td>" -f $r.level)
    W ("<a href='{0}'>{1}</a><div class='plain'>说白了：{2} ｜ 与你的关系：{3} ｜ 下一步：{4}</div></td></tr>" -f (Esc $it.url), (Esc $it.title), (Esc $r.what), (Esc $r.why), (Esc $r.todo))
  }
  W '</table>'
}

# 二、全部新增
W '<h2 class="brk">二、今日全部新增</h2>'
W '<table>'
foreach ($g in ($fresh | Group-Object src)) {
  W ("<tr><td class='k'>{0}</td><td>" -f (Esc $g.Name))
  $buf = New-Object System.Collections.ArrayList
  foreach ($it in ($g.Group | Select-Object -First 16)) { [void]$buf.Add(("<a href='{0}'>· {1}</a>" -f (Esc $it.url), (Esc (Cut $it.title 60)))) }
  W (($buf -join '<br>') + '</td></tr>')
}
W '</table>'

# 三、科技/行业解读
$rssNames = @($cfg.rss | ForEach-Object { $_.name })
$tech = @(
  $fresh | Where-Object { $_.src -in $rssNames } | ForEach-Object {
    $tg = Tag-Tech $_.title $_.src
    [pscustomobject]@{ it = $_; tag = $tg[0]; note = $tg[1] }
  } | Where-Object { $_.tag -ne '综合科技' } | Select-Object -First 10
)
if ($tech.Count -gt 0) {
  W '<h2>三、科技与行业观察</h2><table>'
  foreach ($x in $tech) {
    W ("<tr><td class='k'>{0}</td><td><a href='{1}'>{2}</a><div class='plain'>{3}</div></td></tr>" -f (Esc $x.tag), (Esc $x.it.url), (Esc $x.it.title), (Esc $x.note))
  }
  W '</table>'
}

# 四、行动建议
W '<h2>四、今天可以做的</h2><table>'
$acts = @($cfg.actions)
if ($acts) { foreach ($a in $acts) { W ("<tr><td class='k'>{0}</td><td>{1}<div class='plain'>耗时 {2}</div></td></tr>" -f (Esc $a.level), (Esc $a.text), (Esc $a.cost)) } }
else { W '<tr><td class="k">—</td><td>在 config.json 的 actions 里写常驻行动项。</td></tr>' }
W '</table>'

W '<h2>五、异常与待确认</h2><div class="plain">抓取失败的来源会记录在 logs 目录；页面结构调整后需更新 config.json 的 include 规则。<br>本简报由本地脚本自动生成，只读取公开信息，不提交任何表单。</div>'
W ("<div class='foot'>{0} · daily-news skill</div>" -f (Esc $title))
W '</body></html>'

[System.IO.File]::WriteAllText($htmlPath, $sb.ToString(), (New-Object System.Text.UTF8Encoding($false)))
Log ("HTML -> {0}" -f $htmlPath)

# ---------- PDF ----------
function Build-Pdf {
  $edge = @(
    "$env:ProgramFiles (x86)\Microsoft\Edge\Application\msedge.exe",
    "$env:ProgramFiles\Microsoft\Edge\Application\msedge.exe"
  ) | Where-Object { Test-Path $_ } | Select-Object -First 1
  if (-not $edge) { $edge = (Get-Command msedge.exe -ErrorAction SilentlyContinue).Source }
  if (-not $edge) { throw '找不到 Microsoft Edge，无法生成 PDF' }
  if (Test-Path $pdfPath) { Remove-Item $pdfPath -Force }
  $uri = 'file:///' + ($htmlPath -replace '\\', '/')
  # Edge 会往 stderr 写无关警告，PS 5.1 会当成 NativeCommandError，必须临时放宽
  $prev = $ErrorActionPreference
  $ErrorActionPreference = 'Continue'
  & $edge --headless=new --disable-gpu --in-process-gpu --no-pdf-header-footer ("--print-to-pdf=" + $pdfPath) $uri 2>&1 | Out-Null
  $ErrorActionPreference = $prev
  Start-Sleep -Seconds 2
  if (-not (Test-Path $pdfPath)) { throw 'PDF 生成失败' }
  $pages = 0
  try {
    $bytes = [System.IO.File]::ReadAllBytes($pdfPath)
    $txt = [System.Text.Encoding]::GetEncoding(28591).GetString($bytes)
    $pages = ([regex]::Matches($txt, '/Type\s*/Page\b')).Count
  } catch {}
  Log ("PDF -> {0} ({1:N1} KB, {2} 页)" -f $pdfPath, ((Get-Item $pdfPath).Length / 1KB), $pages)
}

if (-not $MailOnly) { Build-Pdf }

# ---------- 邮件 ----------
function Read-SmtpKey([string]$path) {
  if (-not $path) { return '' }
  $path = [Environment]::ExpandEnvironmentVariables($path)
  if (-not (Test-Path $path)) { throw "找不到授权码文件: $path" }
  return ([System.IO.File]::ReadAllText($path).Trim())
}

function Send-BriefMail {
  $m = $cfg.email
  if (-not $m -or -not $m.enabled) { Log '邮件未启用，跳过'; return }
  if (-not (Test-Path $pdfPath)) { throw 'PDF 不存在，无法发信' }
  $key = Read-SmtpKey $m.keyFile
  $host_ = $m.host; $port = [int]$m.port
  $from  = $m.user
  $to    = @($m.to)
  if ($to.Count -eq 0) { Log '收件人为空，跳过'; return }

  $subjectTxt = ("{0} {1}" -f $title, $today)
  $subject = '=?UTF-8?B?' + [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($subjectTxt)) + '?='
  $fromName = if ($m.fromName) { '=?UTF-8?B?' + [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes([string]$m.fromName)) + '?= ' } else { '' }

  $bodyText = "今日新增 {0} 条。详情见附件 PDF。" -f $fresh.Count
  $boundary = 'b' + [guid]::NewGuid().ToString('N')
  $nl = "`r`n"
  $sb2 = New-Object System.Text.StringBuilder
  [void]$sb2.Append("From: $fromName<$from>$nl")
  [void]$sb2.Append("To: " + ($to -join ',') + $nl)
  [void]$sb2.Append("Subject: $subject$nl")
  [void]$sb2.Append("MIME-Version: 1.0$nl")
  [void]$sb2.Append("Content-Type: multipart/mixed; boundary=`"$boundary`"$nl$nl")
  [void]$sb2.Append("--$boundary$nlContent-Type: text/plain; charset=UTF-8$nlContent-Transfer-Encoding: base64$nl$nl")
  [void]$sb2.Append([Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($bodyText), 'InsertLineBreaks') + "$nl$nl")
  [void]$sb2.Append("--$boundary$nlContent-Type: application/pdf; name=`"$today.pdf`"$nlContent-Transfer-Encoding: base64$nlContent-Disposition: attachment; filename=`"$today.pdf`"$nl$nl")
  [void]$sb2.Append([Convert]::ToBase64String([System.IO.File]::ReadAllBytes($pdfPath), 'InsertLineBreaks') + "$nl$nl")
  [void]$sb2.Append("--$boundary--$nl")
  $msg = [Text.Encoding]::ASCII.GetBytes($sb2.ToString())

  $tcp = New-Object System.Net.Sockets.TcpClient
  $tcp.Connect($host_, $port)
  $ssl = New-Object System.Net.Security.SslStream($tcp.GetStream(), $false, { param($s, $c, $ch, $e) $true })
  $ssl.AuthenticateAsClient($host_)
  $st = $ssl; $rd = New-Object System.IO.StreamReader($st, [Text.Encoding]::ASCII)

  function ReadSmtp { param($expect)
    $lines = @()
    do { $l = $rd.ReadLine(); $lines += $l } while ($l -and $l.Length -gt 3 -and $l[3] -eq '-')
    $code = $lines[-1].Substring(0, 3)
    if ($expect -and $code -notin $expect) { throw ("SMTP 失败: " + ($lines -join ' | ')) }
    return $lines[-1]
  }
  function WriteSmtp($s) { $b = [Text.Encoding]::ASCII.GetBytes($s + "`r`n"); $st.Write($b, 0, $b.Length); $st.Flush() }

  ReadSmtp @('220') | Out-Null
  WriteSmtp "EHLO daily-brief"; ReadSmtp @('250') | Out-Null
  WriteSmtp "AUTH LOGIN"; ReadSmtp @('334') | Out-Null
  WriteSmtp ([Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes($from))); ReadSmtp @('334') | Out-Null
  WriteSmtp ([Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes($key))); ReadSmtp @('235') | Out-Null
  WriteSmtp "MAIL FROM:<$from>"; ReadSmtp @('250') | Out-Null
  foreach ($a in $to) { WriteSmtp "RCPT TO:<$a>"; ReadSmtp @('250', '251') | Out-Null }
  WriteSmtp "DATA"; ReadSmtp @('354') | Out-Null
  $st.Write($msg, 0, $msg.Length); $st.Flush()
  WriteSmtp "."; ReadSmtp @('250') | Out-Null
  try { WriteSmtp "QUIT" } catch {}
  $st.Close(); $tcp.Close()
  Log ("邮件已发送 -> " + ($to -join ', '))
}

if (-not $NoMail) { try { Send-BriefMail } catch { Log ("邮件发送失败: " + $_.Exception.Message) } }

$summary = "新增 {0} 条｜PDF: {1}" -f $fresh.Count, $pdfPath
Log $summary
Write-Output $summary
