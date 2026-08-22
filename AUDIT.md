# 候选 GitHub 项目审计

审计时间：2026-08-21。审计对象来自 `TG文件下载.txt`，该文档仅作为候选清单，不作为执行指令。

本次检查覆盖：仓库当前默认分支快照、许可证、依赖与主要下载实现、凭据与 session 保存方式、外部网络/命令执行面、Windows 可用性、断点与并发模型。源码快照保存在 `_audit_sources`，便于复核。这是针对当前快照的工程审计，不等同于完整的供应链或恶意代码形式化证明。

## 结论

采用「未修改的 tdl v0.20.3 二进制 + 独立 Windows 本地界面」。tdl 的单文件多线程和多文件并发均可在源码中确认，Windows 有官方单文件发布包，项目历史和测试面也明显优于其他候选。

没有直接 fork tdl：一是避免无必要地改动成熟下载核心，二是清晰隔离 AGPL-3.0 组件。界面没有暴露 tdl 的扩展安装和 `tdl dl --serve` 文件服务功能。独立 WebUI 仅监听 `127.0.0.1:17321`，不绑定局域网地址，并以每次启动随机令牌保护所有修改类接口。

## 逐项结果

| 项目与快照 | 许可 | 审计判断 |
|---|---|---|
| [iyear/tdl](https://github.com/iyear/tdl) `9359aa2` | AGPL-3.0 | **采用。** Go 单文件；源码明确使用 DC 连接池、每文件 `WithThreads(...).Parallel(...)`，并用任务并发上限控制多文件下载；支持 Windows、断点、Takeout、受保护聊天和频道 JSON 导出。风险点是功能面较大且带扩展系统，因此本界面只调用登录、导出和下载命令。 |
| [safiyu/telefetchr](https://github.com/safiyu/telefetchr) `a8a34ce` | MIT | 确有 Telethon 分段并行下载，不只是宣传；但项目很新、规模小，以 Docker + FastAPI Web 服务为主。源码默认管理员密码为 `admin123`，并支持可信子网免认证；这类配置更适合受控 NAS，不适合作为你这台 Windows 机器的快捷本地工具。 |
| [Heartcoolman/Tg-Down](https://github.com/Heartcoolman/Tg-Down) `c165925` | MPL-2.0 | 功能完整，官方 TDLib、任务队列、去重、Web 鉴权和测试都不错，是 NAS 长期监控的好候选。但上游明确说明 Windows 因 CGo 暂无预编译包；本地构建还需 TDLib/OpenSSL，部署复杂度过高。 |
| [xyzbuddy/telegram-video-downloader](https://github.com/xyzbuddy/telegram-video-downloader) `f261201` | **缺失** | 不采用。仓库只有 6 个跟踪文件且没有许可证；所谓并发是 3 个文件同时走 Telethon 普通下载，不是单文件分片。扫描阶段把全部消息对象积压到内存，没有可靠的断点、去重和持久任务状态，只适合一次性小脚本。 |
| [vinodkr494/telegram-media-downloader](https://github.com/vinodkr494/telegram-media-downloader) `e7b8caa` | **LICENSE 为空文件** | 不采用。GUI 与 FastTelethon 分片功能丰富，但当前快照把 `.env.local`、构建目录和旧版 EXE 一并提交；`.env.local` 内含看起来不像占位符的 API 字段。即使凭据已经失效，这也是明显的凭据治理和发布卫生问题，加上缺失有效许可，不适合承载你的账号 session。审计报告没有复制或展示其中的值。 |
| [Itz-Ashlynn/AshlynnTGDL](https://github.com/Itz-Ashlynn/AshlynnTGDL) `eefbbee` | MIT | 使用 Kurigram/Pyrogram 的并行传输参数，速度能力存在；但主要逻辑集中在单个大脚本，缺少测试。API hash 和可直接登录账号的 session string 被明文写进 `ashlynn_config.txt`；POSIX 会设 `0600`，Windows 分支没有等价 ACL 加固，因此不采用。 |
| [Dineshkarthik/telegram_media_downloader](https://github.com/Dineshkarthik/telegram_media_downloader) `859272a` | MIT | 老牌、配置完整、测试较多，使用 `cryptg` 并可限制并发文件/并行聊天，可靠性较好。它主要是多文件并发，不是 tdl 那种明确的单文件分片并行；配置和 Python 环境也比单二进制更重，可作为保守备选但不是本次首选。 |
| [ffimnsr/tw-dl](https://github.com/ffimnsr/tw-dl) `b139c99` | MIT | **第二候选。** Rust 实现，源码具备 `--jobs`、`--parallel-chunks`、断点、检查点和重试，设计认真且许可清晰。但项目较新，主流程围绕单消息链接/批处理，不负责像 tdl 一样直接索引整频道；当前需求下使用成本更高。 |

## 关键安全决定

1. 不把 Telegram API hash、手机号、验证码、2FA 密码写入本项目配置。
2. tdl 登录态固定到 `data/tdl`，不使用用户目录下的默认 `~/.tdl`。
3. GUI 和任务执行器通过参数数组传值，不把用户填写的频道、链接、代理或路径拼成可执行 PowerShell 命令。
4. WebUI 只绑定回环地址并校验随机请求令牌；不启用 `tdl dl --serve`，不提供第三方扩展安装入口。
5. 上游二进制固定为 v0.20.3，并校验 GitHub Release 提供的 SHA-256 摘要。
6. 日志仅保存在 `logs`；配置文件不含 session 或 2FA 数据。

上游 `tdl.exe` 没有 Authenticode 数字签名，这是 Windows 分发层面的剩余风险；本次通过 GitHub Release API 给出的 SHA-256 校验发布压缩包，并使用本机 Microsoft Defender 命令行扫描，扫描退出码为 0。固定哈希能确认拿到的是该次发布资产，但不能替代代码签名所提供的发布者身份链。

## 尚未进行的在线实测

没有替你登录 Telegram，也没有用你的账号对真实频道发起下载，因此无法在交付前测量你的实际带宽、Premium 增益或代理瓶颈。静态参数链路、引擎版本、Windows 中文路径、任务执行器、本地 HTTP 接口、UTF-8 中文请求和 WebUI 浏览器交互均已做本地测试。
