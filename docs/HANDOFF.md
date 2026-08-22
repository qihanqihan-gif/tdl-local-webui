# TG 本地媒体下载器：开发交接

交接日期：2026-08-22

## 一句话说明

这是一个面向普通用户的非官方本地 Telegram 媒体下载器：使用原创 HTML/CSS/JavaScript WebUI 和 Windows 控制层，调用未修改的 `iyear/tdl v0.20.3` 完成登录、消息定位、频道导出和并发下载。

它不是 Telegram 客户端，也不是 tdl fork。当前定位是 Windows Preview；跨平台目标见 [CROSS_PLATFORM_ROADMAP.md](./CROSS_PLATFORM_ROADMAP.md)。

## 当前可用状态

- 工作区：项目根目录（本文中的所有相对路径均以此为基准）
- 启动：双击 `TG下载器.cmd`
- 停止：页面底部关闭，或双击 `关闭WebUI.cmd`
- 本地地址：`http://127.0.0.1:17321/`
- tdl：`0.20.3`，commit `9359aa2`，Go `1.25.8 windows/amd64`
- tdl EXE SHA-256：`e451a5d78b1dc94c436aba7245efbc7ac95deef1aacc9a014d3dc055a87c6169`
- 已生成朋友测试包：`dist/TG本地媒体下载器-v0.4.0-windows-x64.zip`
- 测试包 SHA-256：`24a8bdee1efab4f3a1080421ef5b14459e22d43eb89e021e744cf576fdf28b58`
- 包内 20 个清单文件已复算通过，并从白名单暂存目录在隔离端口成功启动。

当前工作区 `data/tdl` 内含真实 Telegram session。它只用于本机运行，绝不能提交、上传、复制进测试包或交给其他开发者。

## 已做出的关键决定

1. **下载核心不魔改。** 使用未修改的官方 tdl 二进制，固定版本与哈希。
2. **包装层独立。** WebUI 和控制脚本使用 MIT，tdl 单独遵循 AGPL-3.0。
3. **本地优先。** 服务只监听 `127.0.0.1`，修改接口需要每次启动随机令牌。
4. **不开放危险功能。** 不暴露 tdl 扩展安装和内置文件服务。
5. **前端继续使用 Web 技术。** 不迁移 WPF；半透明视觉复用通用分层/缓存原则，用 CSS 实现。
6. **未来控制层使用 Go。** 跨平台后仍以独立进程方式调用 tdl，不导入 `tdl/core`。
7. **未来桌面壳优先 Wails。** 保留浏览器 WebUI，同时提供本机窗口。
8. **Android 暂不立项。** 先把桌面三平台做好。

## 目录与职责

| 路径 | 作用 | 是否可公开 |
|---|---|---|
| `web/` | WebUI 页面、样式和交互 | 可以 |
| `app/WebServer.ps1` | Windows 本地 API、配置、任务和静态文件服务 | 可以 |
| `app/Invoke-TdlPlan.ps1` | 按计划顺序调用 tdl | 可以 |
| `app/Progress.ps1` | 清理终端控制符并把 tdl 输出转换为结构化进度 | 可以 |
| `app/Login-Telegram.ps1` | 终端登录和桌面端导入 | 可以 |
| `app/Start-WebUI.ps1` | 启动后台并打开浏览器 | 可以 |
| `app/Stop-WebUI.ps1` | 使用本地令牌关闭服务 | 可以 |
| `app/TGDownloader.ps1` | 已停用的旧 WPF 原型 | 暂留，后续删除 |
| `packaging/Build-Portable.ps1` | 白名单生成 Windows ZIP | 可以 |
| `packaging/` 其他文件 | 发行 README 和第三方声明模板 | 可以 |
| `third_party/tdl/` | tdl 许可证和来源 | 必须公开保留 |
| `bin/tdl.exe` | 未修改的上游二进制 | Release 可包含；源码仓库可改为构建时下载 |
| `data/` | session、令牌、PID 和任务计划 | **绝不能公开** |
| `downloads/`、`exports/`、`logs/` | 用户内容和运行记录 | **绝不能公开** |
| `_audit_sources/` | 候选项目审计快照 | 不进入仓库/发行包 |
| `_package_temp/`、`_reasonix_work/`、`.playwright-cli/` | 本项目或其他 agent 的临时构建和测试产物 | 不进入仓库/发行包 |
| `dist/` | 本地生成的发行包 | 不提交；通过 GitHub Releases 发布 |

## 当前实现流程

### 消息链接模式

```text
WebUI POST /api/start
  -> 校验 token、链接、目录、线程和代理
  -> 写入 data/plan-*.json
  -> Invoke-TdlPlan.ps1
  -> tdl dl -u <message-link> ...
  -> stdout/stderr 写入 logs，同时生成 data/task-state.json
  -> /api/status 返回任务总进度、当前文件、速度和 ETA
```

### 整频道模式

```text
tdl chat export -c <target> -o exports/tdl-export-*.json
  -> tdl dl -f <export.json>
```

### 登录

- session 固定存放在工作区 `data/tdl`；
- namespace 固定为 `tg-local-v1`；
- 当前支持二维码、手机号验证码和 Telegram Desktop 导入；
- 当前登录交互仍在 PowerShell 窗口完成；
- 已验证 Windows Telegram Desktop 导入成功，且可以选择不注销原桌面端会话。

## 已通过的验证

- PowerShell 脚本语法解析；
- JavaScript 语法检查；
- tdl 版本、提交和 EXE SHA-256；
- 本地服务只绑定回环地址；
- API 健康、配置、状态和 UTF-8 中文错误；
- 真实浏览器 WebUI 渲染与链接校验；
- 真实账号桌面端 session 导入；
- 使用本机代理验证 Telegram 会话可连接；
- 真实消息视频下载成功（用户验证）；
- portable ZIP 白名单打包、隐私扫描、重新解压启动；
- ZIP 清单 20 个文件逐一复算 SHA-256。
- 来源自动建文件夹、批量空间预检、节流与失败重试；
- 结构化进度解析、Worker 集成测试、完成状态对齐；
- 自定义背景格式/大小校验、仅本机保存、恢复默认；
- 桌面与 390px 窄屏浏览器检查，无横向溢出。
- tdl `.FileCaption` 正文优先命名，消息 ID 与原文件名兜底；
- 链接下载前预分析（最多 40 条）与相册 `GroupedID` 完整清单；
- 文件清单持久保留、筛选、滚动和可调高度，修复终端截断路径导致的多文件合并；
- 面板透明度、模糊强度和背景遮罩本地持久化；
- 用户停止与后台异常退出分开记录 `exitReason` 和退出码。

## 当前已知限制

### 产品体验

- 首次登录仍弹终端，二维码/验证码没有完全嵌入网页；
- 没有退出账号/清除 session 按钮；
- 保存目录是文本框，没有系统目录选择器；
- 只有一个当前任务，没有持久任务历史、队列管理和手动选择重试；
- 日志已折叠，常见错误仍未建立完整的用户友好分类；
- 没有自动更新、更新签名或版本检查；
- tdl 上游二进制没有 Authenticode 签名，Windows 可能显示 SmartScreen 提示。

### 工程与发布

- 当前目录还不是 Git 仓库；
- 真实 `config.json` 已排除，公共仓库使用 `config.example.json`；初始化 Git 前仍需检查其他 agent 临时目录未被纳入；
- PowerShell、`HttpListener`、注册表、`taskkill.exe`、`explorer.exe` 和 `.cmd` 使控制层只适用于 Windows；
- 当前打包脚本只生成 Windows x64；
- macOS/Linux 尚未做真实 session、文件权限、系统代理和桌面目录导入测试；
- 已有 Windows CI 与 Release 自检；第三方资产仍由仓库内固定二进制提供，尚未改为 CI 可重复下载；
- macOS 代码签名/notarization 与 Linux 包格式尚未确定。

## 下一位开发者的推荐执行顺序

### P0：GitHub 发布卫生

1. 新建通用根 README，移除“当前账号已导入”和本机 `7897` 代理说明。
2. 新增 `config.example.json`；将真实 `config.json` 加入 `.gitignore` 并由首次启动生成。
3. 检查 `.gitignore` 后再初始化 Git；首次提交前运行秘密和大文件扫描。
4. 选择不冒充官方的仓库名，例如 `tdl-local-webui`。
5. 添加项目截图、架构图、使用边界、第三方声明和安全说明。
6. 建立 Windows GitHub Actions：语法检查、隐私扫描、打包、清单、Release artifact。
7. 不要提交现有 `dist`，Release 应由 CI 从干净 checkout 生成。

P0 完成定义：GitHub 仓库从全新 clone 可以生成与本地等价的无 session Windows ZIP。

### P1：首次登录与账号生命周期

1. 设计 `/api/login/start`、`/api/login/input`、`/api/login/status`、`/api/logout`。
2. 捕获 tdl 登录进程输出并转换为有限状态，不把任意终端内容直接当 HTML。
3. 在网页显示二维码、验证码、2FA 和桌面端账号选择。
4. 登录成功后主动做无聊天标题泄漏的连通性检查。
5. 退出账号时先确认，并只删除本项目 namespace/session。

P1 完成定义：新用户不看终端即可登录、下载、退出并重新登录。

### P2：任务与诊断

1. 将当前单任务状态扩展为持久队列；
2. 为计划、日志和下载任务分配稳定 ID；
3. 增加最近任务、重试、取消和断点继续；
4. 将常见错误分类为网络、代理、权限、消息不可访问、磁盘、Flood Wait；
5. 生成脱敏诊断包，排除 session、手机号、链接和频道标题。

### P3：Go 控制器与跨平台

严格按 [CROSS_PLATFORM_ROADMAP.md](./CROSS_PLATFORM_ROADMAP.md) 的 M2/M3 执行。迁移时保持现有 API 行为，先建立兼容测试，再替换 PowerShell 服务。

### P4：Wails 桌面壳与视觉完善

1. 用同一前端构建产物创建 Wails 窗口；
2. 增加托盘、目录选择器、通知和单实例；
3. 将当前 CSS 毛玻璃与自定义背景迁移为可复用设计 token，并保留无 backdrop-filter 回退；
4. 保留 `--web` 浏览器模式，不把服务器/NAS 用户锁进桌面壳。

## 公开发布前检查

- [ ] `git status` 中没有 `data`、下载、日志、审计快照、临时目录和发行 ZIP；
- [ ] 全仓库扫描不到用户名、本机绝对路径、端口代理、账号 ID、手机号和 session；
- [ ] README 面向全新用户，不描述开发机当前登录状态；
- [ ] 包从干净 checkout 构建，而不是从正在使用的工作区复制；
- [ ] tdl 版本、提交、资产名和 SHA-256 与官方 Release 一致；
- [ ] LICENSE、AGPL-3.0、SOURCE 和 THIRD_PARTY_NOTICES 完整；
- [ ] 首次登录、消息链接、整频道、代理、停止和重启实测；
- [ ] 安全提示准确说明上游二进制签名状态；
- [ ] 项目描述包含 unofficial，不暗示 Telegram/tdl 官方背书；
- [ ] Release Notes 写明平台、架构、已知限制和升级影响。

## 不允许破坏的安全边界

- 不把 `data/tdl` 移出本项目控制的数据目录；
- 不记录验证码、2FA、API hash 或 session 内容；
- 不把本地服务改为默认监听 `0.0.0.0`；
- 不去掉修改请求 token；
- 不接受任意命令、任意 tdl 参数或扩展安装；
- 不用 shell 字符串拼接用户输入；
- 不自动注销用户现有 Telegram Desktop 会话；
- 不把公开发行和当前私人工作目录混为一体。

## 复现 Windows 发行包

在工作区运行：

```powershell
powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass `
  -File .\packaging\Build-Portable.ps1 -Version 0.4.0
```

输出位于 `dist`，同时生成 ZIP SHA-256 sidecar。打包脚本采用明确白名单复制，并扫描已知本机信息；不要改为“压缩整个工作区”。

## 待产品负责人决定

1. 公共仓库名称和 GitHub 账号/组织；
2. 第一个公开版本叫 `v0.1.0-preview` 还是 `v0.1.0`；
3. P1 登录完成后再公开，还是先以 Preview 收集反馈；
4. Go 控制器是否继续 MIT（推荐）以及贡献者协议需求；
5. tdl 更新采用固定人工升级，还是受控自动 PR（推荐固定人工审核）；
6. macOS 是否投入 Developer ID 与 notarization；
7. Linux 首个正式包采用 tar.gz、AppImage 还是同时提供 deb。
8. 正式终端用户发行前的 Telegram `api_id` 策略：推动 tdl 上游支持自定义应用凭据，或维护最小化、可审计的 tdl 分支；不得把个人 `api_hash` 写入公开仓库。
