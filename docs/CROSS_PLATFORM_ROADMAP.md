# 跨平台路线图

更新时间：2026-08-21

## 结论

下载核心 `iyear/tdl` 已经具备跨平台发布基础。macOS 和 Linux 同样有可直接运行的本机二进制，只是文件通常叫 `tdl`，不使用 Windows 的 `.exe` 后缀。

当前项目还不能把 Windows ZIP 简单改名后直接放到 macOS/Linux。可复用的是 Web 前端、业务规则和 tdl 命令模型；需要替换的是 Windows PowerShell 控制层、启动器和系统集成代码。

目标路线：

1. 保持 Windows Preview 可用并收集反馈；
2. 用 Go 重写本地控制器，继续把 tdl 作为独立进程；
3. 先交付跨平台浏览器 WebUI；
4. 再用 Wails 将同一套前端包装成桌面窗口，同时保留浏览器模式。

官方依据：

- [tdl Releases](https://github.com/iyear/tdl/releases)
- [tdl 预编译安装说明](https://github.com/iyear/tdl/blob/master/docs/content/en/getting-started/installation.md)
- [Wails 支持平台](https://wails.io/docs/gettingstarted/installation/)
- [WPF 仅运行在 Windows](https://learn.microsoft.com/en-us/dotnet/desktop/wpf/overview/)

## 当前哪些部分可以复用

| 部分 | 跨平台状态 | 处理方式 |
|---|---|---|
| `web/index.html`、`web/app.js`、`web/style.css` | 基本可直接复用 | 保持浏览器标准 API，不加入 Windows 专有 ActiveX/COM |
| tdl 登录、导出、下载命令模型 | 可复用 | 建立统一参数数组和进程适配器 |
| 工作区目录模型 | 可复用 | 全部改用平台无关路径 API |
| 本地回环 Web 服务、安全令牌 | 设计可复用 | 用 Go `net/http` 重写实现 |
| 会话命名空间 `tg-local-v1` | 可复用 | 各平台仍固定到应用数据目录 |
| 下载计划 JSON | 可复用 | 给计划格式补 schema 测试 |
| PowerShell `HttpListener` 服务 | Windows 偏向 | 替换为 Go 控制器 |
| `.cmd`、`powershell.exe` 启动器 | Windows 专用 | 改成各平台启动器或 Wails 外壳 |
| 注册表系统代理检测 | Windows 专用 | 抽象平台代理发现；显式代理优先 |
| `taskkill.exe` / `explorer.exe` | Windows 专用 | 改成平台进程组和系统打开 API |
| Telegram Desktop 路径探测 | 平台相关 | 分平台实现并允许用户手选 tdata 目录 |
| 旧 `app/TGDownloader.ps1` WPF 窗口 | Windows 专用且已停用 | 保留一段过渡期后删除，不移植 |

## 目标架构

```text
                    ┌─────────────────────┐
                    │ HTML / CSS / JS UI  │
                    └──────────┬──────────┘
                               │
              ┌────────────────┴────────────────┐
              │                                 │
      浏览器 http://127.0.0.1             Wails 桌面窗口
              │                                 │
              └────────────────┬────────────────┘
                               │
                    Go Local Controller
          配置 / 状态 / 队列 / 日志 / 系统集成 / 安全令牌
                               │
                     tdl Process Adapter
                               │
          ┌────────────────────┼────────────────────┐
          │                    │                    │
    tdl.exe / Windows      tdl / macOS         tdl / Linux
```

Go 控制器不得直接导入 `tdl/core`。继续通过参数数组调用未修改的 tdl 进程，以保持包装层与 AGPL-3.0 下载核心的许可边界清晰。

## 首批发行矩阵

| 发行目标 | tdl 上游资产 | 本项目包形式 | 优先级 |
|---|---|---|---|
| Windows 10/11 x64 | `tdl_Windows_64bit.zip` | portable ZIP，后续可加安装包 | P0 |
| macOS Intel | `tdl_MacOS_64bit.tar.gz` | `.app` + DMG/ZIP | P1 |
| macOS Apple Silicon | `tdl_MacOS_arm64.tar.gz` | `.app` + DMG/ZIP | P1 |
| Linux x64 | `tdl_Linux_64bit.tar.gz` | tar.gz，后续考虑 AppImage/deb | P1 |
| Linux arm64 | `tdl_Linux_arm64.tar.gz` | tar.gz | P2 |

暂不承诺 Windows x86、Linux 小众架构和 Android。上游存在更多架构资产不代表本项目前端已经测试或支持这些环境。

## 平台适配边界

### 可执行文件

- Windows：`bin/tdl.exe`
- macOS/Linux：`bin/tdl`
- macOS/Linux 解压后必须保留可执行权限；发行流程应验证，而不是要求用户猜测 `chmod`。
- 启动时执行 `tdl version`，校验版本、提交和目标架构。

### 应用数据

开发期继续支持 portable 模式，将 `data`、`downloads`、`exports` 和 `logs` 放在程序目录。正式安装版应改用平台应用数据目录，并允许用户单独选择下载目录：

- Windows：`%LOCALAPPDATA%` 下的应用目录；
- macOS：`~/Library/Application Support`；
- Linux：遵循 XDG Base Directory。

不要把 session 放进 macOS `.app` 内部、Linux 只读安装目录或 Windows `Program Files`。

### 系统操作抽象

控制器至少需要以下接口：

```text
OpenBrowser(url)
OpenFolder(path)
PickDirectory()
DetectSystemProxy()
FindTelegramDesktopData()
StartProcess(executable, args, environment)
StopProcessTree(gracePeriod)
GetAppDataDirectory()
GetDownloadDirectory()
```

对应实现：

- Windows：ShellExecute/Explorer、注册表代理、Job Object 或进程树终止；
- macOS：Launch Services/`open`、系统代理配置、进程组信号；
- Linux：`xdg-open`/桌面门户、环境变量或桌面代理配置、进程组信号。

显式填写的代理始终优先。跨平台默认还应识别 `HTTP_PROXY`、`HTTPS_PROXY` 和 `ALL_PROXY`；系统代理探测失败时直接连接，不把探测失败当作致命错误。

### Telegram Desktop 导入

不同安装渠道的数据目录不同，尤其 Linux 的原生包、Flatpak 和 Snap。自动探测只作为便利功能，必须保留“选择 Telegram Desktop 数据目录”入口。

候选路径只能作为待验证列表，不应写死为唯一位置：

- Windows：Roaming/Local AppData 下的 Telegram Desktop；
- macOS：`~/Library/Application Support` 下的 Telegram Desktop；
- Linux：用户本地 share、Flatpak 或 Snap 的应用数据目录。

每个平台都要用真实 Telegram Desktop 账号完成一次导入测试，并验证“选择不注销原桌面端”后原客户端仍在线。

## 分阶段实施

### M0：公开 Windows Preview

目标：让当前版本能安全进入 GitHub。

- 初始化 Git 仓库，建立通用 README 和截图；
- 将本机 `config.json` 改为运行数据，仓库只保留 `config.example.json`；
- 保持 `data/`、下载、日志、审计快照和临时目录永不进入版本控制；
- GitHub Actions 在 Windows runner 上生成 portable ZIP 和 SHA-256；
- Release 附带 tdl 许可证、来源、固定版本和完整哈希；
- 将项目标为 unofficial frontend，不冒充 Telegram 或 tdl 官方项目。

完成标准：全新 Windows 用户只根据 README 就能完成首次登录和消息链接下载。

### M1：Windows 产品化

目标：先解决真实用户最容易卡住的体验问题。

- 登录完全进入 WebUI：二维码显示、验证码/2FA 输入、桌面端导入状态；
- 增加退出账号和清理本地会话；
- 系统目录选择器；
- 任务队列、最近任务、重试和可读错误；
- 脱敏诊断包；
- 玻璃主题、浅色/深色主题、reduced-motion 和默认回退；
- 前端不再显示 `.cmd` 等 Windows 专用文案。

完成标准：普通用户不需要观察 PowerShell 窗口即可完成主要流程。

### M2：Go 控制器

目标：去除业务运行时对 PowerShell 的依赖。

- 建立 `cmd/tg-local-controller`；
- 用 Go `net/http` 实现当前 API；
- `embed` 前端静态资源；
- 使用 `os/exec` 参数数组调用 tdl，禁止 shell 字符串拼接；
- 实现跨平台进程终止、日志、路径和代理接口；
- 迁移配置并保留旧版兼容读取；
- 为链接解析、计划生成、路径约束和 API 令牌建立测试。

完成标准：Windows 不安装 PowerShell 扩展也能运行；Linux/macOS 上 API 和 WebUI 冒烟测试通过。

### M3：跨平台 CLI/WebUI 预览

目标：先证明控制层跨平台，再增加桌面外壳。

- GitHub Actions 分别在 Windows、macOS、Linux runner 构建；
- 按目标下载并校验官方 tdl 资产；
- 每个平台生成独立包，不把多个架构混装进一个 ZIP；
- 完成端口、路径、代理、停止进程和打开目录测试；
- macOS 验证 Gatekeeper、签名和 notarization 路线；
- Linux 验证可执行权限与主流桌面环境。

完成标准：三平台都能从干净包启动、登录、粘贴消息链接下载并正常停止。

### M4：Wails 桌面外壳

目标：提供真正的软件窗口，同时复用全部 WebUI。

- 单实例窗口、托盘、原生目录选择、通知和关闭策略；
- 保留 `--web` 模式，服务器/NAS 用户仍能只开浏览器；
- 不复制 WPF 实现；半透明视觉继续以 CSS 伪玻璃和稳定回退实现；
- 各平台使用本机 WebView，不引入完整 Chromium/Electron。

完成标准：浏览器模式和桌面模式使用同一业务 API、同一前端构建产物。

## 安全与许可不变量

1. tdl 保持未修改，并固定版本、提交、上游来源和哈希。
2. session、验证码、2FA、手机号和 API 凭据不进入日志、诊断包、Release 或 CI artifact。
3. 本地服务器默认只监听回环地址；所有修改请求继续校验随机令牌。
4. 不开放 tdl 扩展安装和 `tdl dl --serve`。
5. 用户输入只能作为参数数组传给进程，不能拼接 shell 命令。
6. 公开包必须包含包装层许可证、tdl AGPL-3.0、第三方声明和来源。
7. 自动更新只接受签名/哈希验证通过的清单和资产。

## 暂不做的内容

- Android/iOS 原生客户端；
- 绕过 Telegram 权限或访问控制；
- 公网托管多人下载服务；
- 直接链接或修改 tdl 核心；
- 为追求半透明而迁移到 Windows-only WPF；
- 在第一版同时支持所有上游 CPU 架构。

## 跨平台验收清单

每个正式支持的平台必须独立完成：

- [ ] 从全新发行包启动，不依赖开发机目录；
- [ ] tdl 版本、提交、架构和哈希正确；
- [ ] 只监听回环地址；
- [ ] 首次登录、重启后复用 session、退出账号；
- [ ] 公开与私有消息链接下载；
- [ ] 整频道扫描与下载；
- [ ] 中文、空格和 Unicode 路径；
- [ ] 代理显式配置、环境变量代理和无代理；
- [ ] 断点继续、停止任务和退出时无孤儿进程；
- [ ] 打开下载目录和目录选择器；
- [ ] 包中无 session、日志、本机用户名和本机代理；
- [ ] 许可证、来源、版本和 SHA-256 完整；
- [ ] 系统安全提示和签名状态在 README 中准确说明。
