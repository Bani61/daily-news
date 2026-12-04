# daily-news

每天自动跑一次的「增量信息早报」：把一组 RSS 和网页列表里的公开信息抓下来，只保留今天新增的部分，按规则定级并用大白话写解读，最后渲染成中文 PDF，可选自动发邮件。

> 设计目标：把一个「早上 6 点想看的东西」压到一页到几页里，重点是**今天变了什么**，不是把首页搬一遍。

## 特性

- **增量对比**：标题指纹 + 本地快照（`state/last_seen.json`），第二次跑就只报新增。
- **规则化解读**：`P0–P3` 分级，每条给「说白了 / 与你的关系 / 下一步」，不堆砌标题。
- **来源可配**：RSS（RSS 2.0 / Atom）与任意列表页（正则白名单筛链接），改 `config.json` 即可，不动代码。
- **PDF 输出**：Edge 无头打印，A4、中文字体自带，页数由分页规则控制。
- **邮件推送**：手写 SMTP（`SslStream` + `AUTH LOGIN`），支持多个收件人、PDF 附件；授权码从独立文件读，不进配置文件。
- **三种运行模式**：正式跑、`-DryRun`（忽略快照全量当新增）、`-NoMail`（只出文件）、`-MailOnly`（补发当天 PDF）。
- **零依赖**：Windows PowerShell 5.1 + Microsoft Edge，不需要 Node、Python 或任何模块。

## 目录结构

```
daily-news/
├─ SKILL.md                 # 作为 DSH skill 使用时的说明
├─ README.md
├─ LICENSE                  # PolyForm Noncommercial 1.0.0
├─ config.example.json      # 配置模板
└─ scripts/
   └─ daily-brief.ps1       # 主程序
```

## 快速开始

```powershell
git clone https://github.com/<you>/daily-news.git
cd daily-news
Copy-Item config.example.json config.json
# 编辑 config.json：换成你自己的信息源、输出目录、兴趣规则
powershell -NoProfile -ExecutionPolicy Bypass -File scripts\daily-brief.ps1 -Config config.json -DryRun -NoMail
```

第一次跑会生成 `<outputDir>\<日期>.pdf`。确认版面满意后去掉 `-DryRun` 就是增量模式。

## 配置说明

| 键 | 说明 |
|---|---|
| `title` | 简报标题 / 邮件主题 |
| `outputDir` | 输出目录，支持环境变量，如 `%USERPROFILE%\Documents\DailyBrief` |
| `maxItemsPerSource` | 每源最多几条，默认 5 |
| `rss` | `[{name, url, exclude}]`，`exclude` 是标题过滤正则 |
| `pages` | `[{name, url, include, exclude}]`，`include` 匹配 `<a href>`，用来剔除导航 |
| `interests` | `[{level, patterns, what, why, todo}]`，顺序匹配、先命中先定级 |
| `techTags` | `[{label, patterns, note}]`，科技/行业条目的标签与用法 |
| `actions` | `[{level, text, cost}]`，常驻行动项 |
| `email` | `{enabled, host, port, user, fromName, keyFile, to[]}` |

### 邮件配置示例

```json
"email": {
  "enabled": true,
  "host": "smtp.example.com",
  "port": 465,
  "user": "you@example.com",
  "fromName": "早报机器人",
  "keyFile": "C:\\keys\\smtp-auth.txt",
  "to": ["you@example.com", "someone@example.com"]
}
```

`keyFile` 里只放一行授权码/应用专用密码。程序不做任何落盘日志的密钥输出。

## 定时执行

Windows 计划任务：

```powershell
schtasks /create /tn "DailyBrief" /sc daily /st 06:00 ^
  /tr "powershell -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File \"C:\path\to\scripts\daily-brief.ps1\""
```

DSH 定时任务（`schedule_create`）：

```
DTSTART;TZID=Asia/Shanghai:20260101T060000
RRULE:FREQ=DAILY
```

prompt 让模型执行脚本并汇报「新增几条 + PDF 路径」即可。

## 实现要点 / 踩过的坑

1. **UTF-8 带 BOM**：PowerShell 5.1 读无 BOM 的中文脚本会按 GBK 解析报 ParseError。仓库里的 `scripts/daily-brief.ps1` 已带 BOM，编辑后请保持。
2. **ExecutionPolicy**：系统策略为 `Restricted` 时只能 `powershell -ExecutionPolicy Bypass -File` 调用。
3. **PDF**：`msedge.exe --headless=new --disable-gpu --in-process-gpu --no-pdf-header-footer --print-to-pdf=<out> file:///<html>`；分页靠 `h2.brk { page-break-before: always }`。
4. **SMTP**：.NET `SmtpClient` 在部分环境 TLS 握手直接断（`net_io_connectionclosed`），改为 `TcpClient + SslStream + AUTH LOGIN`，465 隐式 SSL 最稳。
5. **关键词匹配要放在截断之前**：长标题先截断再匹配会失配，本项目实测踩过。
6. **403 站点**：部分站点对脚本 UA 或非校园网直接 403，换列表页或站内 RSS，不要在脚本里硬绕。
7. **去重顺序**：去重必须发生在渲染之前，否则同一批条目会在不同分区重复出现。

## 许可证

[PolyForm Noncommercial License 1.0.0](LICENSE) —— 仅限非商业用途使用、修改与分发。商业使用需另行获得授权。
