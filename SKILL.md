---
name: daily-news
description: 从一组 RSS 与网页列表（院校通知、科技媒体、行业站点）每天抓一次公开信息，与上次快照做增量对比，用固定规则把条目分成 P0–P3 并写出人话解读，渲染成一页到多页的中文 PDF（Edge 无头打印），可选手写 SMTP 推送邮件；支持 -DryRun / -NoMail / -MailOnly 与 Windows 计划任务或 DSH 定时任务串联。Generate a daily delta news brief from RSS and HTML list pages, tag and explain items with plain-language rules, render it to PDF with headless Edge, and optionally mail it out.
---

# daily-news：每日增量信息早报

给一组「会天天变的公开信息源」，产出一份「今天新增了什么、为什么和我有关、今天能做什么」的中文 PDF 早报，可选自动发邮件。

## 一句话流程

```powershell
# 1) 复制配置并改源
Copy-Item config.example.json config.json

# 2) 干跑（忽略快照，全量当新增）
powershell -NoProfile -ExecutionPolicy Bypass -File scripts\daily-brief.ps1 -Config config.json -DryRun -NoMail

# 3) 正式跑（增量 + 生成 PDF + 发邮件）
powershell -NoProfile -ExecutionPolicy Bypass -File scripts\daily-brief.ps1 -Config config.json
```

产物落在 `config.outputDir`：`YYYY-MM-DD.html`、`YYYY-MM-DD.pdf`、`state\last_seen.json`、`logs\`。

## 配置要点（config.json）

| 键 | 作用 |
|---|---|
| `title` | 简报标题，也用于邮件主题 |
| `outputDir` | 输出目录，支持 `%USERPROFILE%` 这类环境变量 |
| `maxItemsPerSource` | 每个源最多取几条（默认 5） |
| `rss[]` | `{name,url,exclude}`；支持 RSS 2.0 `<item>` 与 Atom `<entry>` |
| `pages[]` | `{name,url,include,exclude}`；`include` 是对 `href` 的正则白名单，用来筛掉导航链接 |
| `interests[]` | `{level,patterns,what,why,todo}`，命中即定级并给出三段式解读 |
| `techTags[]` | `{label,patterns,note}`，给科技/行业条目打标签和一句用法 |
| `actions[]` | `{level,text,cost}`，常驻行动项 |
| `email` | `{enabled,host,port,user,fromName,keyFile,to[]}`，授权码读 `keyFile`，不写进配置文件 |

## 判定与解读规则

- 增量：标题去空白后取前 60 字做 ID，与 `state\last_seen.json` 对比，命中即跳过；状态文件只保留出现过的 ID。
- 定级：按 `interests` 数组顺序匹配，先命中先定级，全不命中落 P3。
- 解读：每条给「说白了 / 与你无关的点不必深读 / 下一步」，避免只堆标题。

## 已知坑位

1. **脚本必须存成 UTF-8 带 BOM**，否则 Windows PowerShell 5.1 按 GBK 解析中文会 ParseError。
2. 系统 `ExecutionPolicy` 若是 `Restricted`，必须用 `powershell -ExecutionPolicy Bypass -File` 调用，不要直接跑 `.\daily-brief.ps1`。
3. PDF 用 `msedge.exe --headless=new --print-to-pdf`，参数里带 `--in-process-gpu` 更稳；页码多时用 `h2.brk { page-break-before: always }` 控制分页。
4. 邮件走 `TcpClient + SslStream + AUTH LOGIN`，因为 .NET `SmtpClient` 在部分机器上 TLS 直接断连；465 端口隐式 SSL 直连最省事。
5. 有的站点对脚本访问返回 403（服务器级封锁），此时换列表页或改用站内 RSS，不要在脚本里绕。
6. 页面结构变了就更新 `pages[].include` 正则；不要改抓取逻辑。
7. 关键词匹配要作用在**截断前**的全文上，否则长标题被截断后失配（本项目踩过）。

## 定时执行

- Windows：`schtasks /create /tn DailyBrief /sc daily /st 06:00 /tr "powershell -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File <路径>\scripts\daily-brief.ps1"`
- DSH：用 `schedule_create`，rrule 写 `DTSTART;TZID=Asia/Shanghai:20261205T060000` + `FREQ=DAILY`，prompt 里让它跑上面的命令并汇报结果。

## 许可证

PolyForm Noncommercial License 1.0.0（仅限非商业用途），见 `LICENSE`。
