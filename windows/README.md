# Codex Health · Windows

Tauri 2 + Vue 3 + TypeScript + Rust 应用，当前版本 **0.1.5**。沿用与 macOS 一致的黑白配色和统计口径，新增独立的 OpenAI API 用量费用和 DeepSeek 余额页面。

## 功能

| 功能 | Windows 实现 |
| --- | --- |
| 健康报告 | 七天及五小时额度、今日/周用量、近期回复速度、上下文和权限提醒 |
| 使用趋势 | 近七个自然日与近 24 小时 Token 增量趋势 |
| 模型与效率 | 有效轮次、平均端到端耗时、加权回复速度、缓存命中率；Spark 单独显示额度 |
| 项目与用量 | 今日/七天/30 天范围、完整路径、详情、手动关注、复制和打开目录 |
| 预测与风险 | 1/6/24 小时消耗速度加权，样本不足时回退到周期平均速度 |
| 历史记录 | 30 天按小时/模型/项目聚合，筛选、搜索、分页，额度周期及其 Token 总量 |
| 重置历史 | 用户点击后只读查询 ChatGPT 当前账户历史，账户或目录变化时丢弃旧结果 |
| 权限提醒 | 安装/修复/卸载 PermissionRequest Hook，系统通知、已读/忽略、保留期和清理 |
| 外观 | 跟随系统/浅色/深色，扁平/玻璃 C/H 图标，任务栏和托盘同步切换 |
| 常驻查看 | 托盘、88×88 额度悬浮球、300×245 用量摘要，拖动位置持久保存 |
| OpenAI API 用量与费用 | 组织月度费用、文本 Token/请求数、消费上限与预算剩余估算 |
| DeepSeek 余额 | 总可用余额、充值余额和未过期赠金，独立服务商密钥和币种显示 |
| 应用更新 | 设置 → 关于检查版本；点击下载并安装，按架构选择并校验更新签名 |
| 周用量小票 | 白色锯齿边、小票预览、1080px PNG 导出，统一 C/H 图标 |

Windows 用悬浮摘要提供桌面常驻查看；macOS WidgetKit 系统小组件依赖 Apple 平台，不直接移植。尚未增加开机启动（当前 macOS 设置也没有该项）。

## 能耗与读取

- Ctrl+1 至 Ctrl+8 切换主页面，Ctrl+R 刷新当前页。图表获得焦点后可用左右方向键读取各时段的值。
- 两个窗口共享一个后端刷新任务，前端不轮询读取；新结果通过事件同步。
- 前台至少每 5 分钟，后台至少 15 分钟；Windows 省电模式或低电量时至少 30 分钟。用户选择更长间隔时保留该选择。
- 隐藏窗口停止界面计时；可见窗口仅在额度或速度样本到期时使用一次性计时器。无待处理权限事件时不启动权限维护计时。
- 按文件元数据复用缓存；追加读取只读取增量及首尾校验片段。缓存保留解析检查点、数值和统计元数据，不保存消息正文、命令参数或登录令牌。
- 缓存与目录隔离，重启可复用；无变化刷新不读取源 JSONL、不重复写缓存、不重建聚合。时区变化及统计边界会使聚合失效。
- 图标解码缓存按样式和浅深色复用；同内容的偏好和位置文件跳过写入。

上述验证证明读取量、写入和唤醒减少；没有测得 Windows 实机电池续航提升比例。

## 数据与登录

首次选择 `%USERPROFILE%\.codex` 或实际 Codex 主目录，也可只选 `sessions` / `archived_sessions`。所选目录和设置会持久保存，不主动扫描默认用户目录。

Token 按所选目录统计，不区分账户。选择主目录后，原生后端读取该目录的 `auth.json` 以识别 ChatGPT 登录边界，隔离额度和预测；令牌不进入 WebView、不存入统计缓存。仅选会话目录或使用 API Key 时继续统计 Token，登录额度暂停。账户切换立即清空旧额度，等待当前账户的本地新采样。

会话解析只提取用量、时间、项目、模型及额度。用户主动查询重置历史时，后端使用当前登录向固定 ChatGPT 地址发送只读请求；检查应用更新只访问本仓库公开的更新清单，下载安装只访问发布文件，不使用 ChatGPT 登录凭据，也不上传会话正文。权限 Hook 只记录有限的事件元数据，不接管允许/拒绝决策；安装会备份并合并 `hooks.json`，保留第三方 Hook，需在 Codex `/hooks` 中检查并信任。

## 开发与打包

需要 Node.js 22.12+、Rust stable、Visual Studio Build Tools 的 C++ 桌面开发、Windows SDK 和 WebView2 Runtime。

```powershell
cd windows
npm ci
npm run tauri dev
powershell -ExecutionPolicy Bypass -File .\build-windows.ps1 -Architecture all
```

脚本默认构建 x64 和 ARM64，可单独选择 `x64` 或 `arm64`。NSIS 安装包位于 `src-tauri/target/<目标>/release/bundle/nsis/`；检查应用 EXE 的 PE 架构并输出 SHA-256。当前未配置 Windows 发布签名证书。

```powershell
npm run build
npm test
cargo test --locked --manifest-path usage-core/Cargo.toml
cargo test --locked --lib --manifest-path src-tauri/Cargo.toml
cargo check --locked --manifest-path src-tauri/Cargo.toml
```

浏览器开发服务器仅提供 UI 预览，无法访问本机记录。统计测试使用合成目录；界面验收的 IPC、权限事件和重置历史为测试脚本注入的合成值，生产代码无模拟数据。

## 2026-10-13 验证

- Vue 类型检查、生产构建和 12 项前端测试通过，包括检查更新、下载进度、防重复安装、网络失败与签名失败状态。
- Rust 统计核心 18 项测试通过，包括追加、半行、EOF 撤回、重启缓存、账户隔离、同日多次重置及速度到期。
- 原生后端 6 项测试通过，包括省电调度、权限数据过滤、到期维护和第三方 Hook 保留。
- Windows x64 / ARM64 MSVC 目标编译检查通过；六个页面、浅深色、小票、项目详情、筛选和悬浮摘要完成浏览器合成数据验证。
- 未连接真实账户查询重置历史，也未执行真实权限 Hook 安装。

Windows 实机仍需验收：WebView2 启动、真实记录对账、账户切换、原生托盘与通知、置顶拖动、多显示器/DPI、PNG 保存和 NSIS 安装卸载。编译与浏览器验证不代表这些实机行为已通过。

## 统计口径

`total_token_usage` 为累计数，连续事件取非负增量；累计回退时开始新计数段，重复事件不累加。缓存输入含于输入，推理输出含于输出。回复速度采用近 15 分钟有效轮次的总输出 / 总耗时；没有可靠增量基线的轮次不计入。日期使用本机时区，七天包含今天与前六天。优先 canonical `codex` 七天额度；最新 canonical 过期后不借用其他额度。读取异常明确提示统计可能不完整。

## Windows 0.1.5 更新

- 同步 macOS 的 OpenAI API 用量与费用、DeepSeek 余额页面。API 页不依赖本机 Codex 目录选择；OpenAI 月度数据按 UTC 日桶统计，包含当天已记录费用；DeepSeek 人民币/美元分别展示。
- 「设置 → API」支持直接输入或从不超过 16 KB 的 UTF-8 文本导入单个密钥。导入只填入遮罩输入框，确认服务商并点击「保存到凭据管理器」后，才由原生后端写入 Windows 凭据管理器的独立命名记录，只在当前用户、本机持久保存；读取只返回配置状态，原始密钥不返回 WebView、不存入偏好或统计缓存。
- OpenAI 费用与用量要求 Admin API Key 的 `api.usage.read`，组织消费上限要求 `api.management.read`；充值余额仍以官方账单页为准。DeepSeek 使用普通 API Key 查询总可用余额、充值余额和未过期赠金。
- 仅向固定官方地址发送 GET 请求，禁用跳转，不调用模型、不上传会话正文。按需查询，5 分钟内复用内存结果，手动刷新立即查询。分页不完整时不显示不完整汇总；换密钥会清空旧账户数据并拒绝旧请求回写。DeepSeek 查询失败保留带时间的上次成功结果，首次失败不显示为零余额。
- 本地前端生产构建、18 项前端测试、18 项统计核心测试和 16 项原生后端测试通过。后端测试在 macOS 主机执行，不代表 Win32 凭据保存已通过实测。新增 API 页面采用 Playwright 与虚构 IPC 数据验证，不访问真实账户或读取真实 Codex 会话。
- [Windows x64 / ARM64 原生 CI](https://github.com/niujt/CodexMeter/actions/runs/41189868777) 均通过生产构建、18 项前端测试、18 项统计核心测试和 16 项原生后端测试。源码提交 `04b3ac6457e466ed31697e641911b19f3ace9772`，标签与安装包见 [windows-v0.1.5](https://github.com/niujt/CodexMeter/releases/tag/windows-v0.1.5)。
- 本机独立核对两份公开下载安装包的源提交、PE 架构、字节长度、SHA-256 与固定更新公钥的 Minisign 签名；篡改包均被拒绝，公开下载文件与审核产物逐字节一致。两种架构更新清单已同步至 `windows/update/latest.json`，下载区同时提供安装包、签名、校验文件和清单。
- x64 SHA-256：`a9dc4c51e7a9e061d6a6cdeef5dda1e9ca2534462513cdbb13639380c064a381`。
- ARM64 SHA-256：`9b5cfe4377c3ffe7fb6acdfd0949acc6e6975e241223be18a74613d2a94802de`。
- NSIS 实际安装升级、WebView2 启动、真实凭据管理器保存/导入与账户余额查询仍待 Windows 实机验收；未配置 Authenticode 证书。本次没有在本机安装或重启用户应用，没有清理构建产物。

## Windows 0.1.3 更新

- 额度解析独立于 Token 统计，只有额度变化的记录也会更新，不影响累计 Token 基线。
- 七天、五小时和 Spark 额度显示真实采样时间，明确标注本地采样、非实时。15 分钟后当前数字变为 `—`，另列上次额度；旧数据不再用于当前预测。
- 解析缓存升级后自动重读原文件，恢复旧解析器漏掉的额度记录。
- 在设置 → 关于点击“检查更新”，有新版时可点击“下载并安装更新”。只在用户点击后下载，安装前由 Tauri 验证更新签名，安装时 Windows 应用会退出。
- 更新清单位于 `windows/update/latest.json`，按 `windows-x86_64` 和 `windows-aarch64` 指向各自安装包。新发布完成后更新此清单，不受 macOS 最新 Release 影响。

GitHub Actions 的 `Windows installers` 工作流分别在 Windows x64 和 ARM64 原生 Runner 运行测试、构建 NSIS 安装包，输出程序 EXE、安装包、更新签名、架构及 SHA-256 清单。手动运行 `windows/build-windows.ps1` 时需提供 `TAURI_SIGNING_PRIVATE_KEY`（文件路径或内容）；CI 使用同名仓库 Secret。私钥保存在仓库外，不得提交；发布后先校验两份包，再更新静态更新清单。

首次从 0.1.1 / 0.1.2 升级需要手动安装 0.1.3；安装后具备后续版本的应用内更新入口。更新包签名与 Windows Authenticode 签名不同，当前未配置 Authenticode 证书。
