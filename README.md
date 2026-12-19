# Codex Health

Codex Health 是查看 Codex 用量与 7 天额度的桌面工具。可按项目、模型和会话追踪本机 Token 消耗，比较今天与昨天同期的用量，并查看当前账户额度的重置时间和预计续航。

macOS 提供原生菜单栏、健康报告和 WidgetKit 桌面小组件。Windows 提供 Dashboard、额度悬浮球和摘要卡片。

界面采用「外围 Liquid Glass + 内部极简 Flat Content」：侧栏和工具栏使用系统材质，数据、图表和列表保持黑白灰扁平布局。支持浅色、深色和跟随系统外观；macOS 26 及以上使用 Liquid Glass，较早版本使用系统材质。

在「设置 → 通用 → 外观 → 应用 Logo」中可选择黑白扁平版或玻璃黑白版。黑白扁平版作为默认，切换 Dock、应用内 Logo 和菜单栏标识无需重启；浅色外观使用白底黑字，深色外观使用黑底白字；Finder 中的安装包图标使用黑白扁平版。

> Token、模型和项目统计在本机读取与计算，不上传会话内容或用量数据。账户额度使用当前 Codex 登录向 ChatGPT 查询；凭据只在内存中使用。

## 下载

| 平台 | 安装包 |
| --- | --- |
| macOS 15+（Intel / Apple Silicon） | [下载 1.0.44 DMG](https://github.com/niujt/CodexMeter/releases/download/macos-v1.0.44/CodexMeter-1.0.44-macos.dmg)，打开后将 `Codex Health.app` 拖入 Applications。[版本说明](https://github.com/niujt/CodexMeter/releases/tag/macos-v1.0.44) |
| macOS 上一版 | [下载 1.0.43 DMG](https://github.com/niujt/CodexMeter/releases/download/macos-v1.0.43/CodexMeter-1.0.43-macos.dmg) |
| Windows x64 / ARM64 | [Windows 构建与打包说明](windows/README.md#开发与打包) |

Windows 0.1.5 的 GitHub Release 已下架。Windows 安装包支持应用内更新签名，实际安装升级、原生拖动、置顶和不同 DPI 效果仍待目标机器实测。

当前发布包使用本机开发签名以确保 WidgetKit 扩展能被 macOS 识别；macOS 首次打开时可能提示无法验证开发者。请前往“系统设置 → 隐私与安全性”，在页面底部找到 Codex Health 的提示后选择“仍要打开”。

macOS 主要界面截图来自 1.0.33 的独立演示应用。同期对比动图、悬浮摘要预览和 Windows 截图也使用虚构数据。

## macOS 演示

今天的本机 Token 用量涨了？点击菜单栏里的同期对比，可以查看增量最大的项目、模型和小时，以及非缓存输入、缓存输入和输出分别变了多少。

![从菜单栏用量突增提示打开项目同期对比（演示数据）](docs/screenshots/macos-usage-comparison.gif)

同期对比使用今天和昨天各自从零点开始、截至同一已结束整点的本机会话统计。有昨天基线且净增量达到 100 万 Token、增幅达到 25% 时，菜单栏摘要会显示提示。「项目与用量 → 用量对比」也可直接打开同期对比。账户额度与本机 Token 各自独立统计。

菜单栏和桌面小组件可显示 7 天额度预计能否撑到下次重置。估算使用近期额度变化或当前周期均速，采样失效后暂停预测。

## 健康报告

![Codex Health 黑白灰健康报告：浅色模式（演示数据）](docs/screenshots/dashboard.png)

<details>
<summary>查看深色模式</summary>

![Codex Health 黑白灰健康报告：深色模式（演示数据）](docs/screenshots/dashboard-dark.png)

</details>

<details>
<summary>应用 Logo 切换</summary>

默认使用 N 品牌图标，也可选择原有玻璃黑白版。两种样式均随应用显示模式切换浅色和深色。

| 外观 | N 品牌（默认） | 玻璃黑白版 |
| --- | --- | --- |
| 浅色 | <img src="Resources/Assets.xcassets/FlatAppIconLight.imageset/FlatAppIconLight.png" width="128" alt="N 品牌浅色图标"> | <img src="Resources/Assets.xcassets/GlassAppIcon.imageset/GlassAppIcon.png" width="128" alt="浅色玻璃 Logo"> |
| 深色 | <img src="Resources/Assets.xcassets/FlatAppIcon.imageset/FlatAppIcon.png" width="128" alt="N 品牌深色图标"> | <img src="Resources/Assets.xcassets/GlassAppIconDark.imageset/GlassAppIconDark.png" width="128" alt="深色玻璃 Logo"> |

</details>

## 菜单栏摘要

手动或定时刷新会查询当前账户额度，账户重置后无需等待本地新增会话。查询失败会保留上次采样并显示原因。仅选择会话目录或未登录 ChatGPT 时，应用只读取本机用量。

菜单栏会显示当前 7 天额度剩余比例；点击后可快速查看额度、重置时间、平均回复速度、今日用量和权限提醒，并打开完整详情。

macOS 菜单栏弹窗和健康报告也可显示 Skydive 额度。[共享套餐](https://help.openai.com/en/articles/20001745-using-skydive-on-mac-and-windows)显示 Codex 账户的 5 小时和 7 天剩余比例与重置时间，无法单独拆分 Skydive 消耗。[独立试用](https://help.openai.com/en/articles/20001753-skydive-holiday-promo)仅使用账户或本机会话中明确标为 Skydive 的额度记录。缺少记录时不推算剩余分钟，也不将独立额度计入 Codex 预测。

<img src="docs/screenshots/menu-popover.png" width="320" alt="当前菜单栏摘要（演示数据）">

## 桌面小组件（WidgetKit）

在 macOS 桌面编辑模式中添加“Codex Health”小组件。小号展示额度概览，中号同时展示今天、近 7 天、本月用量、7 天额度与当前上下文。

![当前 WidgetKit 小号与中号视图（演示数据）](docs/screenshots/widgetkit-widgets.png)

上图是当前 WidgetKit 内容视图的独立预览；桌面上的外框、背景材质和尺寸由 macOS 控制，会随系统版本与小组件样式变化。

如果之前安装过旧版临时签名包，请先退出并移除 `/Applications/Codex Health.app`，再安装最新版并启动一次，然后重新打开桌面小组件编辑器搜索“Codex Health”。

### 悬浮摘要组件预览

项目中的 `DesktopWidgetView` 是另一套 300 × 245 的悬浮摘要视图，目前未接入主应用入口。它展示三段用量、上下文及短周期额度；示例中的 16% 表示 5 小时额度已用比例。

| 浅色 | 深色 |
| --- | --- |
| <img src="docs/screenshots/desktop-widget.png" width="300" alt="浅色悬浮摘要组件预览"> | <img src="docs/screenshots/desktop-widget-dark.png" width="300" alt="深色悬浮摘要组件预览"> |

## 使用趋势

![Codex Health 使用趋势（演示数据）](docs/screenshots/usage-trends.png)

## 模型与效率

![Codex Health 模型与效率（演示数据）](docs/screenshots/model-efficiency.png)

## 项目与用量

按今天、近 7 天或近 30 天查看项目用量和模型占比。点击某个模型的占比，可查看该模型在所选项目和日期范围内的会话明细，包括 Token、最后活动时间和归档状态。

![Codex Health 项目与用量（演示数据）](docs/screenshots/projects-usage.png)

<details>
<summary>查看项目模型会话明细</summary>

![项目内的模型会话明细（演示数据）](docs/screenshots/project-model-sessions.png)

</details>

## 预测与风险

![Codex Health 预测与风险（演示数据）](docs/screenshots/forecast-risk.png)

## 历史记录

![Codex Health 历史记录（演示数据）](docs/screenshots/history.png)

## Windows 界面与悬浮摘要

Windows 版沿用黑白灰 Dashboard，支持悬浮球和摘要卡片两种样式。Windows 当前源码版本为 0.1.5，支持独立的 OpenAI API 用量费用、DeepSeek 余额和服务商密钥配置；发布与实机验证范围见 [Windows 说明](windows/README.md)。

以下 Windows 截图来自前端界面与虚构演示数据，悬浮球截图为原尺寸；截图不代表 Windows 原生安装、置顶或 DPI 实测结果。

![Windows 健康报告：浅色模式（演示数据）](docs/screenshots/windows-dashboard.png)

<details>
<summary>查看 Windows 深色模式</summary>

![Windows 健康报告：深色模式（演示数据）](docs/screenshots/windows-dashboard-dark.png)

</details>

### 悬浮球

悬浮球显示七天剩余额度，可拖动并记住位置，双击打开 Dashboard；外观跟随主界面的浅色、深色或系统主题。没有有效额度或额度已到期时显示「—」。

| 浅色悬浮球 | 深色悬浮球 |
| --- | --- |
| <img src="docs/screenshots/windows-floating-light.png" width="88" alt="Windows 浅色悬浮球，剩余额度 72%（演示数据）"> | <img src="docs/screenshots/windows-floating-dark.png" width="88" alt="Windows 深色悬浮球，剩余额度 72%（演示数据）"> |

### 摘要卡片

在悬浮样式中选择摘要卡片，查看今日用量、近 7 天用量、上下文与短周期剩余额度；示例中的 84% 是 5 小时额度剩余比例。

| 浅色 | 深色 |
| --- | --- |
| <img src="docs/screenshots/windows-summary-light.png" width="300" alt="Windows 浅色摘要卡片（演示数据）"> | <img src="docs/screenshots/windows-summary-dark.png" width="300" alt="Windows 深色摘要卡片（演示数据）"> |

### 周用量小票

在 Dashboard 点击「导出小票」，预览后保存纯白背景 PNG，适合分享近七天的本机 Token 用量。

<img src="docs/screenshots/windows-receipt-full.png" width="320" alt="纯白周用量小票（演示数据）">

## 功能

- 菜单栏显示 7 天额度剩余百分比，图标和文字对比度由系统随外观自动调整
- 今日、近 7 天、本月 Token 用量，以及输入、输出、缓存和推理 Token 分类
- 当前会话上下文进度与 7 天额度重置倒计时
- 用量预测：按近 1 / 6 / 24 小时额度变化加权估算
- 项目排名、模型占比与会话用量支持今日、7 天、30 天切换
- 模型占比、有效轮次样本数与端到端平均轮次耗时
- 菜单栏摘要与健康报告显示近 15 分钟平均回复速度（tokens/s）和有效轮次数
- 按日 / 按小时趋势，可按模型或项目筛选
- macOS 本机用量突增提示，可下钻到项目、模型、时段和用量构成
- 低额度、预计提前耗尽、即将重置提醒；阈值和同日去重均可配置
- Codex `PermissionRequest` 权限提醒：系统通知、提示音、菜单栏需要关注数量与最近请求列表
- WidgetKit 桌面小组件：小号展示额度概览，中号展示三段用量、额度与上下文

## 使用

1. 打开构建脚本输出目录中的 `Codex Health.app`；开发构建位于 `dist/debug.*`，发布构建位于 `dist/release.*`。
2. 第一次启动时，选择你的 Codex 数据目录（通常为 `~/.codex`）。
3. 点击菜单栏图标查看摘要；选择“打开详情”查看完整分析。
4. 在桌面编辑模式中添加“Codex Health”小组件。

### 权限提醒

1. 打开 Codex Health 设置中的“提醒”页，开启“Codex 权限提醒”。
2. 应用会把自己的 handler 增量合并到 `~/.codex/hooks.json`，并备份原文件；不会覆盖或删除已有 Hook。
3. 在 Codex 中运行 `/hooks`，检查并信任新安装的 `PermissionRequest` Hook。
4. 可在设置页发送测试提醒、重新检测或修复配置，也可以只卸载 Codex Health 自己的 Hook。

权限 Hook 只观察并上报事件，不会自动允许或拒绝请求。通知默认只显示项目名和工具类型；操作摘要需要手动开启，且会先过滤 token、密码、Authorization、Cookie 等敏感信息。由于 `PermissionRequest` 也可能由 Auto Review 继续处理，界面显示“最近权限请求 / 需要关注”，不把它描述为可靠的“当前待审批”。

选择“不保存”会清空当前目录已保存的提醒历史。新提醒在内存中最多保留 5 分钟，重新开启保存也不会补写。Hook 仍通过本地临时队列传递事件，处理后清理队列文件。

应用会将所选目录保存为 macOS 书签。书签失效时提示重新选择，不会静默切回默认目录；选择新目录前先保存授权，保存失败则保留原目录。

## macOS 多账户管理

从 1.0.43 起，在「设置 → API」选择 OpenAI、DeepSeek 或 Grok，填写用于区分账户的名称和密钥，点击「添加绑定」。也可从只含一个密钥的 UTF-8 文本文件导入，再确认添加。原有 OpenAI、DeepSeek 密钥继续使用旧钥匙串记录，首次识别后显示为「默认账户」。新增绑定各有独立的本机钥匙串记录。

- 健康报告列出所有已绑定账户。点击其中一行进入「API 用量与费用」，当前查看的账户排在首位，其他账户的明细仍可向下滚动查看。原「DeepSeek 余额」入口按服务商筛选。
- 同一服务商在菜单栏只显示一个账户。点击健康报告中的账户、在设置中点击「查看」、手动刷新单个账户、选择「在菜单栏显示」或绑定密钥，都会更新该服务商的选择。重启后保留选择，自动加载和菜单栏整批刷新不切换账户。
- 在「设置 → API」中编辑并替换密钥，或确认解除单个绑定。解除只移除本机绑定和对应钥匙串项，远端密钥仍然有效。解除当前账户后优先显示上一个活跃账户。
- 账户名和 Grok 团队 ID 属于本机配置，请勿将密钥填入名称。查询结果按绑定独立缓存在内存中，账户间不合并金额。多个密钥可能指向同一组织或团队。

## Grok（xAI）预付余额

在 [xAI 控制台](https://console.x.ai/) 获取团队 ID 和具备账单读取权限的 Management Key。进入「设置 → API → Grok」，填写账户名称、Team ID（UUID）和 Management Key。普通推理密钥无法代替管理密钥。参见 [xAI 管理接口指南](https://docs.grok.com/developers/management-api-guide)。

应用仅通过官方 [团队预付余额接口](https://docs.grok.com/developers/rest-api-reference/management/billing) 发送 GET 查询，不调用模型。接口按美分记账，充值为负、消费为正，应用将余额换算为美元展示。预付余额不包含后付费账单或订阅额度。失败时提示原因并保留带时间的上次结果，首次失败显示查询状态。该接入使用官方样例和模拟响应验证，尚未使用真实 xAI 团队账户联调。

## OpenAI API 用量与费用

从 1.0.23 起，可在「设置 → API」输入 Admin API Key，或从只含一个密钥的 UTF-8 文本文件导入。确认添加或替换后，密钥保存在本机钥匙串，不写入偏好、会话统计缓存或安装包。

在详情侧栏选择「API 用量与费用」，查看密钥所属组织的本月消费、文本 API 输入/缓存输入/输出 Token、请求数，以及组织月度消费上限。费用与 Token 是组织数据，与本机 Codex 会话统计、ChatGPT 套餐额度分别展示；费用包含全部 API 消费，文本 Token 接口不涵盖所有音频、图像和存储用量。

费用与用量要求 `api.usage.read`，消费上限要求 `api.management.read`。只有上述三个官方 GET 接口会收到密钥，网络会话不使用磁盘缓存、Cookie 或跳转。进入页面时查询，5 分钟内复用内存结果，手动刷新立即查询；关闭页面后不安排后台轮询。月度统计按 UTC 日桶查询，包含当天已记录数据，并完整读取分页。

未配置组织消费上限时显示「未配置」；权限不足、网络失败及分页不完整单独提示，不显示为零消费。替换密钥会取消旧请求并清空旧组织数据。「预算剩余估算」仅为配置上限减去已记录费用，不能代表充值余额；准确余额请查看[官方账单](https://platform.openai.com/settings/organization/billing/overview)。

## DeepSeek 剩余余额

从 1.0.24 起，在「设置 → API」选择「DeepSeek」，输入普通 DeepSeek API Key，或从只含一个密钥的 UTF-8 文本文件导入。保存后，DeepSeek 使用独立的本机钥匙串记录，OpenAI 的现有密钥保持原有存储位置。安装包与统计缓存不包含密钥。

在详情侧栏选择「DeepSeek 余额」，查看官方返回的总可用余额、充值余额、未过期赠金和余额可用状态。人民币和美元分别展示，不合并换算。只调用 `GET https://api.deepseek.com/user/balance`，不调用模型；网络不使用磁盘缓存、Cookie 或跳转。进入页面时按需查询，5 分钟内复用内存结果，手动刷新立即查询；页面关闭后不安排后台轮询。

查询失败时保留上次成功结果并提示其查询时间，首次失败及缺少余额明细不显示为零余额。换密钥会取消旧请求并清空旧账户数据。余额数据只保存在内存中。本次本地验证使用虚构密钥和官方响应结构，真实 DeepSeek 账户查询、钥匙串保存及升级后的操作需由用户配置后验收。

## macOS 应用内更新

「设置 → 关于 → 检查更新…」使用 Sparkle 的标准更新窗口：检查版本、下载、签名验证，然后安装并重启应用，无需手动拖拽 DMG。关闭设置窗口不会中断已打开的更新窗口；下载可在 Sparkle 窗口取消，网络失败可重试。

仓库包含从已有 GitHub `SPARKLE_PRIVATE_KEY` 导出的公开配置，以及经过签名与篡改拒绝验证的 macOS 更新源；仓库只保存公开配置。Xcode 和构建脚本默认使用 `Resources/Updates.xcconfig`，可用 `UPDATE_XCCONFIG` 显式覆盖。更新源保留最近两个已签名版本；构建和发布验证与用户实际下载、安装、重启验收分别记录。首次从不含更新器的旧版升级仍需安装一次。发布前提与验证步骤见 [macOS 更新发布指南](docs/macos-updates.md)。

## macOS 本地一键发布

在 Mac 上安装 Xcode、Python 3.9+ 和 GitHub CLI，用 `gh auth login` 登录有仓库发布权限的账号。准备好 Apple 签名证书和原有 Sparkle 签名密钥。整个流程在本机执行，无需触发 GitHub Actions。

1. 递增 `Resources/Info.plist` 的版本号和整数构建号。将 `Resources/WidgetInfo.plist` 的两个版本字段都设为新的三段版本号。填写 `updates/macos/release-notes.txt`，将源码和版本配置提交并推送至 `origin/main`，保留原来的 `appcast.xml`。
2. 在项目根目录运行一次以下命令，保持终端打开。

   ```bash
   python3 script/release_macos.py
   ```

3. 打开终端输出的草稿链接，核对版本、说明、DMG 和 SHA-256 文件，手动点击 **Publish release**。脚本每 30 秒检查一次，草稿期间不会推送更新源。请保留原标签、提交和附件，审核期间保持本地与远端 main 不变。应用内更新说明取自本次提交的发布说明文件。
4. 正式发布后，脚本从公开下载地址重新下载两个文件，对照本地文件、GitHub 摘要和校验文件，验证磁盘映像、安装快捷方式及内嵌签名。随后执行 Sparkle 签名、验签和篡改测试，只提交并推送签名后的 `updates/macos/appcast.xml`，再比对线上内容。最后在已安装应用内点击检查更新，验收升级、重启及小组件。

**密钥配置** 默认用 Sparkle 在登录钥匙串中的 `ed25519` 账户，可用 `SPARKLE_ACCOUNT` 指定已有账户。也支持由本机密码管理器临时注入 `SPARKLE_PRIVATE_KEY`，优先于钥匙串。脚本不会从 GitHub Secrets 导出私钥。若仅有 GitHub Secret，需另行取得原密钥备份，切勿生成新密钥替代。Apple 代码签名和 Sparkle 更新签名分别验证，本流程不执行 Apple 公证。

**暂停与恢复** 加 `--draft-only` 可在上传后退出。缺少匹配的钥匙串密钥时也会保留草稿。中断后按终端打印的命令运行 `python3 script/release_macos.py --resume dist/对应的发布目录`，复用原包和草稿，无需重新构建。正式发布前请先确认签名密钥可用。若更新源提交已生成但推送失败，核对提交和远端分支后重试推送。线上比对超时仅表示尚未确认缓存刷新。脚本不会覆盖同名 Release、清理构建目录、安装或重启应用。

## 构建

环境要求：macOS 15+，构建需要带 macOS 26 SDK 的 Xcode 26 或更新版本（使用 Liquid Glass API）。发布脚本会自动使用本机 Apple Development 证书为应用和 WidgetKit 扩展签名；没有开发证书时才回退到临时签名（此模式下小组件可能不会出现在 macOS 选择器中）。

```bash
git clone https://github.com/niujt/CodexMeter.git
cd CodexMeter
./script/build_distribution.sh
```

如需强制使用临时签名进行本地测试，可执行 `SIGNING_MODE=adhoc ./script/build_distribution.sh`。

每次发布使用新的 `dist/release.*` 目录，保留应用、构建产物、DMG、`.sha256` 校验文件和 `release-info.txt`。可通过 `DIST_DIR` 与 `BUILD_DIR` 指定输出目录；如果已有同名应用或发布文件，脚本拒绝覆盖。打包后会验证主应用和 WidgetKit 扩展的版本、可执行文件、签名及 App Group，验证 DMG 完整性，并只读挂载确认包含 `Codex Health.app` 和指向 `/Applications` 的快捷方式。不安装应用，不启动真实会话读取，不自动清理产物。

从 1.0.20 起，小组件的 `CFBundleVersion` 与 `CFBundleShortVersionString` 一致，以匹配 macOS 扩展登记和 WidgetKit 视图校验；主应用仍使用独立递增的整数构建号供 Sparkle 比较更新。打包与 CI 会拒绝不兼容的版本组合。

已有发布包也可以独立复核：

```bash
./script/validate_distribution.sh --dmg /path/to/CodexMeter-1.0.8-macos.dmg
```

开发调试时可以执行：

```bash
./script/build_and_run.sh
```

开发构建同样使用独立的 `dist/debug.*` 目录；`--build-only` 只构建和验证，不启动应用。开发和发布构建将下载的依赖保留在 `output/macos/source-packages`（可用 `SOURCE_PACKAGES_DIR` 调整），并核对已嵌入的 Sparkle 框架、更新器与 XPC helper 签名。脚本保留临时签名和验证文件，删除旧安装或清理产物前应按 `AGENTS.md` 列出目标并获得确认。

### 回归与性能基准

```bash
./script/test_usage.sh
./script/test_usage.sh --benchmark
```

测试只使用生成的虚构会话、临时缓存和测试偏好域，不读取真实 Codex 数据或访问账户接口。默认保留测试产物，输出其目录；`TEST_WORK_DIR` 可指定工作目录。只有确认清理范围后，才设置 `CODEX_HEALTH_TEST_CLEANUP=1` 清理带清理处理的测试夹具及测试偏好域。

两组合成基准串行运行。第一组生成 2,001 个会话文件，其中一个含 20,000 条 Token 事件，记录首次加载、未变化刷新、追加刷新和强制全量解析的耗时与读取字节数。第二组生成 100 个会话，覆盖 7 天和两个模型，连续 9 次向同一文件追加记录，统计每次重新汇总的小时记录数、复用的会话数及耗时中位数。两组都对比追加与全量结果，不以固定耗时作为通过标准。报告保存在各自的合成测试目录中，文件名分别为 `benchmark.json` 和 `aggregation-benchmark.json`。

更新 README 截图时可以执行：

```bash
python3 script/preview_screenshots.py
```

脚本打开独立演示应用，使用真实页面组件和内存中的演示数据，不读取 Codex 会话、登录凭据或真实重置历史。通过侧栏切换页面，通过“演示预览”菜单切换明暗模式、菜单栏摘要、悬浮摘要组件和 WidgetKit 内容视图，再截取窗口。使用 `script/DocumentationSnapshotApp.swift` 提供演示入口与一致的用量数据。默认保留临时构建，可用 `--work-dir /path/to/fresh-directory` 指定新的目录；清理前按项目约定确认精确范围。

## 数据与限制

- 用量来自本机 `.codex/sessions` 和 `.codex/archived_sessions` 下的会话 JSONL 记录，不遍历插件缓存、技能目录或根目录的输入历史；也可直接选择会话目录。不同版本的 Codex 记录格式变化可能影响统计。
- 目录选择由菜单、详情、权限 Hook 和重置历史共用：已选目录优先，否则依次采用应用的 `CodexHome`、`CODEX_HOME`、`HOME/.codex`。选择 `sessions`、`archived_sessions` 或普通会话目录时只统计本地 Token，不推断上级主目录、不读取上级登录凭据，也不安装 Hook。
- Token、模型与项目统计属于所选目录，不能按账户分摊。额度缓存、预测采样和通知去重按目录及登录身份隔离；只在内存中使用请求凭据，偏好中保存身份与文件版本的摘要，不保存访问令牌、原始账户 ID 或登录文件。无法识别 ChatGPT 登录、退出登录或使用 API Key 时，额度与预测暂停，本地 Token 统计继续。
- 首次识别登录以 `auth.json` 修改时间为额度采样边界；运行中发现账户变化后只接受变化之后的新额度事件，并立即清空旧显示、预测和小组件摘要。令牌刷新且身份保持一致时不重置采样；没有可识别用户信息的非 JWT 凭据采用保守的令牌摘要分区。重启或重新选回目录时，若登录文件在未监测期间变化，则重新收紧采样边界，避免重放期间其他账户的额度。旧版无来源信息的全局额度缓存与预测历史不会迁移。
- 会话额度记录缺少可靠的账户标签，上述边界过滤不能证明每条记录的账户归属；同一目录同时运行不同账户的 Codex 实例时，请为每个账户使用独立 `CODEX_HOME`。账号变化后可能需要完成一次新的含额度采样的会话。
- 切换目录会取消旧读取并清空旧结果，过期的进度与请求结果不会覆盖新目录；新目录读取失败只保留该目录已有的结果。登录变化通过所选主目录和 `auth.json` 的文件事件检查，不轮询或扫描其他 Codex 目录。
- 权限 Hook 写入所选主目录的 `hooks.json`，提醒队列与历史按目录分别保存在 `~/.codex-monitor/sources/<目录摘要>/`。切换后仅监测新目录；旧目录的 Hook 和历史保留，切回可继续读取。提醒是目录内的本地会话事件，不代表账户历史。安装和修复只合并应用拥有的 Hook，保留其他 Hook。
- 重置历史按账户和目录保存在本地应用数据目录，重启后先显示已保存记录。首次同步分页读取可用历史；后续利用已保存的事件 ID 和时间边界补取新记录，连续两页均已保存且时间顺序正常时停止，保留重叠页并去重；发现已返回页无序时继续完整分页。接口只使用已知的游标参数，不虚构日期查询参数。进入历史页时，距上次成功同步未满 5 分钟则直接复用本地记录，手动刷新立即补取；超时或连接中断重试一次，同步失败保留已有历史。切换目录、账户或退出登录立即清空当前显示，切回账户时只加载该账户与目录自己的历史；过期请求不会回写。不使用默认目录回退。此接口不是公开稳定 API，认证或接口变化可能导致查询不可用。
- 今日、近 7 天、本月及趋势按累计 Token 计数的增量和发生时间归属；计数下降时作为新计数段处理。历史列表按小时、模型和工作目录汇总。
- 菜单栏、详情窗口和设置共享同一份用量数据。打开详情会优先显示已有结果，仅在数据达到刷新间隔时检查更新；手动刷新立即检查变化文件。
- 本机用量与在线额度并行读取，先完成的结果可以先显示。某一项失败不影响另一项，同一目录的上次完整统计保留原日期。小组件会标记数据不完整，跨日后不把昨天的统计当作今天的用量。
- 首次读取流式解析文件；正常追加时从最后一个完整换行处继续，保留未完成轮次状态，不重复统计末尾记录。追加前检查文件身份、创建时间、大小、修改时间以及旧内容开头和末尾各最多 4 KiB 的摘要；截断、文件替换或检查不通过时完整重读。抽样检查无法识别保持同一文件身份、避开抽样区域的中间内容改写；这种异常需要强制重建。未变化文件复用统计摘要，时间窗口过期仍重新筛选。
- 摘要按会话分别保存在本机缓存目录，单个会话变化只写其摘要；索引仅在文件集合改变时更新。缓存不包含对话正文或末行原文，只保存统计、解析状态和校验摘要。重启后按文件身份、修改时间和大小校验复用；旧版、损坏或日历/时区不匹配的缓存自动重建。被移除的会话从索引排除，旧摘要由系统缓存清理回收。
- 目录条目按目录修改时间与身份复用，避免每次重新列出全部目录。刷新仍检查已知会话文件元数据以发现追加和替换，排序时不重复读取文件属性；文件集合和元数据未变化、没有跨越汇总时间或额度重置边界时复用汇总结果。强制重建会重新列目录并完整读取文件。缓存被系统清理后，下次启动重新读取。
- 会话有变化时，同一小时和额度采样范围内可在内存中复用未变文件的分项统计。跨小时、时间回拨、额度采样范围变化或到达先前记录的未来时间点时会重新汇总。
- 若怀疑统计异常，可在详情工具栏的刷新菜单或菜单栏摘要的“更多”菜单选择“重新读取全部记录”；普通刷新继续使用追加和摘要缓存。
- 进度中的“检查文件”包含复用缓存的文件，“实际读取”仅统计本轮尝试解析的文件，两者分别显示。
- 前台自动刷新遵循设置的间隔；后台使用 macOS 系统调度，基准间隔不低于 15 分钟，允许系统合并或调整执行时机。低电量模式的基准间隔不低于 30 分钟，热压力严重时不低于 60 分钟；休眠时暂停调度。后台额度提醒也会随自动刷新降频，打开摘要及手动刷新可按需立即检查。
- 小组件的签名检查、旧进程识别和系统注册在后台执行。安装路径和签名身份都未改变时，已成功恢复的安装只需刷新时间线。手动刷新仍可触发系统重新注册。
- 权限提醒仅在有事件需要过期或清理时安排一次处理；空历史不维持轮询计时器，内容不变不写文件。关闭菜单弹窗后停止速度重绘，显示时仅安排样本过期更新并按分钟合并；菜单栏文字和额度缓存未变化时也不重复绘制或写入。
- “平均耗时”只使用可配对的用户消息与明确的最终回答或任务完成事件；缺少完成标记的记录不计入有效轮次，不是服务端 API 延迟。
- “近 15 分钟平均回复速度”按窗口内完成的有效轮次计算：输出 Token 总数 ÷ 对应轮次耗时总和。优先使用任务开始事件，否则使用用户消息作为起点；终点为最终回答或任务完成事件。耗时包含思考、工具执行与等待，轮次之间的空闲时间不计入，因此这是端到端平均回复速度。输入 Token 不计入，推理 Token 不重复叠加到输出计数；未完成、已中止、缺少可靠输出增量或耗时异常的轮次不计入。无有效样本时显示“暂无样本”；样本按实际完成时间滚动过期，未变化文件的缓存也会重新筛选。
- 小组件显示最近成功读取的摘要；超过 30 分钟未更新会提示数据可能过期，额度达到重置时间后等待新周期采样。
- 额度预测仅使用当前目录、登录边界及同一重置周期的真实额度采样时间；重复刷新与缓存复用不会制造采样，样本较少时会回退到当前周期平均速度，不再用跨账户的目录 Token 总量推算剩余轮数。
- 这是一个非官方的本地辅助工具，与 OpenAI/Codex 没有隶属关系。

## 隐私

Codex Health 不会上传 `.codex` 目录、会话内容或统计数据。小组件通过 App Group 读取应用写入的本地摘要缓存。
进入历史页自动查询或手动刷新重置历史时，当前登录的访问令牌及账户 ID 只发送到固定 `chatgpt.com` 接口；请求不接受重定向，不保存 Cookie，不刷新或改写登录文件。已同步的重置历史保存在本地应用数据目录的 `CodexMeter/reset-history` 下，只包含事件 ID、类型、时间、同步时间及账户/目录分区摘要，不保存令牌、原始账户 ID、目录路径或会话正文；历史不会上传到其他服务。
