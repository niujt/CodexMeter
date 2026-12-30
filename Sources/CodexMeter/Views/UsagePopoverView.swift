import SwiftUI

struct UsagePopoverView: View {
    let store: UsageStore
    let permissionStore: PermissionStore
    let compact: Bool
    var isVisible = true
    var menuAccounts = APIAccountStore.shared
    @Environment(\.openWindow) private var openWindow
    @Environment(\.colorScheme) private var colorScheme
    @State private var projectRange = 1
    @AppStorage("codexMeter.lowRateThreshold") private var lowRateThreshold = 20
    @AppStorage("codexMeter.deduplicateAlerts") private var deduplicateAlerts = true
    @AppStorage(AppIconStyle.preferenceKey) private var iconStyle = AppIconStyle.flat.rawValue
    @AppStorage(AppAppearance.preferenceKey) private var appearance = AppAppearance.system.rawValue

    var body: some View {
        let now = Date.now
        let comparisonExpiry = store.snapshot.currentUsageComparison(at: now)
            .flatMap { Calendar.current.date(byAdding: .day, value: 1, to: $0.today.start) }
        let dates = [now] + store.snapshot.quotaDisplayDeadlines + [comparisonExpiry].compactMap { $0 }
        TimelineView(.explicit(dates.sorted())) { _ in content }
    }

    private var content: some View {
        Group {
            if store.usesGrok {
                VStack(alignment: .leading, spacing: 14) {
                    QuotaSourcePicker(store: store)
                    GrokBuildView(store: store)
                    Divider()
                    HStack {
                        Button("打开详情") { openDashboard() }.buttonStyle(.borderedProminent)
                        Spacer()
                        Menu("更多", systemImage: "ellipsis.circle") {
                            FloatingSummaryButton(store: store)
                            Divider()
                            Button("退出 Codex Health") { NSApplication.shared.terminate(nil) }
                        }
                        .labelStyle(.iconOnly).fixedSize().help("更多操作")
                    }
                }.padding(16).frame(width: 320)
            } else if compact {
                HealthMenuPopover(store: store, permissionStore: permissionStore, isVisible: isVisible, accounts: menuAccounts)
            } else {
                detailedContent
            }
        }
        .safeAreaInset(edge: .top) {
            if !compact, store.isRefreshing {
                ProgressView(store.loadingMessage)
                    .controlSize(.small)
                    .padding(10)
            }
        }
        .foregroundStyle(DashboardPalette.ink)
        .tint(DashboardPalette.accent)
        .progressViewStyle(FlatProgressStyle())
        .background {
            if compact { DashboardPalette.popoverBackground }
        }
        .preferredColorScheme((AppAppearance(rawValue: appearance) ?? .system).colorScheme)
        .task(id: isVisible) {
            guard isVisible else { return }
            await store.refreshIfNeeded()
        }
    }

    private var detailedContent: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .center) {
                if compact, let rate = store.snapshot.currentSevenDayRate() {
                    let remaining = max(0, 100 - Int(rate.usedPercent.rounded()))
                    let color = DashboardPalette.ink
                    Image((AppIconStyle(rawValue: iconStyle) ?? .flat).assetName(for: colorScheme))
                        .resizable()
                        .interpolation(.high)
                        .scaledToFit()
                        .foregroundStyle(color)
                        .frame(width: 28, height: 28)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Codex Health").font(.headline)
                        Text("7 天额度 · 剩余 \(remaining)%")
                            .font(.caption).foregroundStyle(color)
                    }
                } else {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Codex Health").font(.headline)
                        Text("本机记录").font(.caption).foregroundStyle(DashboardPalette.secondaryInk)
                    }
                }
                Spacer()
                Button {
                    Task { await store.refresh(userInitiated: true) }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.plain).disabled(store.isRefreshing).help("刷新")
            }

            if !compact { HStack(spacing: 10) {
                UsageCard(title: "今天", value: store.snapshot.today.total)
                UsageCard(title: "近 7 天", value: store.snapshot.lastSevenDays.total)
                UsageCard(title: "本月", value: store.snapshot.thisMonth.total)
            }}

            ReplySpeedView(samples: store.snapshot.replySpeedSamples)

            if !compact, store.snapshot.contextWindow > 0 {
                FlatDivider()
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("当前会话上下文")
                        Spacer()
                        Text("\(UsageFormatters.tokens(store.snapshot.currentContextUsed)) / \(UsageFormatters.tokens(store.snapshot.contextWindow))")
                            .monospacedDigit()
                    }
                    .font(.callout.weight(.medium))
                    ProgressView(
                        value: Double(store.snapshot.currentContextUsed),
                        total: Double(store.snapshot.contextWindow)
                    )
                }
            }

            FlatDivider()
            if let weekRate = store.snapshot.sevenDayRate {
                RateLimitView(title: "7 天额度", window: weekRate, sampledAt: store.snapshot.mainRateSampledAt)
                if store.snapshot.currentSevenDayRate() != nil {
                    PredictionView(window: weekRate, velocity: store.measuredVelocity)
                }
            } else {
                Text(store.quotaWaitingMessage)
                    .font(.callout)
                    .foregroundStyle(DashboardPalette.secondaryInk)
            }
            if let quota = store.snapshot.skydiveQuota {
                SkydiveQuotaView(quota: quota)
            }

            FlatDivider()
            if !compact { TokenBreakdownView(usage: store.snapshot.today, sessions: store.snapshot.sessionCount) }
            if !compact, !store.snapshot.topProjects.isEmpty {
                FlatDivider()
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("项目用量排名").font(.callout.weight(.semibold))
                        Spacer()
                        Picker("时间范围", selection: $projectRange) {
                            Text("今日").tag(0); Text("7 天").tag(1); Text("30 天").tag(2)
                        }.pickerStyle(.segmented).frame(width: 190)
                    }
                    ForEach(projects, id: \.name) { project in
                        HStack { Text(project.name).lineLimit(1); Spacer(); Text(UsageFormatters.tokens(project.tokens)).monospacedDigit() }
                    }
                }.font(.caption)
            }
            if !compact, !store.snapshot.panelModels.isEmpty {
                FlatDivider()
                VStack(alignment: .leading, spacing: 4) {
                    Text("模型用量占比（近 7 天）").font(.callout.weight(.semibold))
                    ForEach(store.snapshot.panelModels, id: \.name) { model in
                        HStack {
                            Text(model.name)
                            Spacer()
                            Text("\(model.tokens * 100 / max(1, store.snapshot.lastSevenDays.total))% · \(model.requests) 次")
                                .foregroundStyle(DashboardPalette.secondaryInk)
                            if let seconds = model.averageTurnSeconds {
                                Text("平均 \(UsageFormatters.turnDuration(seconds: seconds))")
                                    .foregroundStyle(DashboardPalette.secondaryInk)
                            }
                            Text(UsageFormatters.tokens(model.tokens)).monospacedDigit()
                        }
                    }
                }.font(.caption)
            }
            if !compact, !store.snapshot.dailyUsage.isEmpty {
                FlatDivider()
                UsageTrendView(records: store.snapshot.recentRecords)
            }
            FlatDivider()
            if compact {
                HStack {
                    Button("打开详情") { openDashboard() }
                        .buttonStyle(.borderedProminent)
                    Button("退出") { NSApplication.shared.terminate(nil) }
                        .buttonStyle(.bordered)
                }
                Picker("低额度提醒", selection: $lowRateThreshold) {
                    ForEach([5, 10, 20, 30, 50, 100], id: \.self) { Text("剩余 \($0)% 以下").tag($0) }
                }
                Toggle("同日提醒去重", isOn: $deduplicateAlerts)
                    .controlSize(.small)
            }
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("输入 \(UsageFormatters.tokens(store.snapshot.today.input)) · 输出 \(UsageFormatters.tokens(store.snapshot.today.output))")
                    Text("\(store.snapshot.sessionCount) 个会话 · \(store.snapshot.fileCount) 个记录文件")
                }
                .font(.caption)
                .foregroundStyle(DashboardPalette.secondaryInk)
                Spacer()
                if !compact { Button("退出") { NSApplication.shared.terminate(nil) }.buttonStyle(.bordered) }
            }

            if let feedback = store.refreshFeedback {
                UsageRefreshFeedbackView(feedback: feedback)
            }
            if let error = store.errorMessage, error != store.refreshFeedback?.detail {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(DashboardPalette.ink)
                    .lineLimit(2)
            }

            if store.isRefreshing {
                Text("正在读取本机 Codex 记录…")
                    .font(.caption)
                    .foregroundStyle(DashboardPalette.secondaryInk)
            } else if store.snapshot.fileCount == 0 {
                VStack(alignment: .leading, spacing: 8) {
                    Text(
                        store.snapshot.dataDirectoryExists
                            ? "未在 \(store.snapshot.dataPath) 找到会话记录"
                            : "无法访问 \(store.snapshot.dataPath)"
                    )
                    .font(.caption)
                    .foregroundStyle(DashboardPalette.secondaryInk)
                    .textSelection(.enabled)

                    Button("选择 Codex 数据目录…") {
                        store.chooseCodexFolder()
                    }
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var projects: [ProjectUsage] {
        switch projectRange { case 0: return store.snapshot.todayProjects; case 2: return store.snapshot.monthProjects; default: return store.snapshot.topProjects }
    }

    private func openDashboard() {
        NotificationCenter.default.post(name: .codexHealthDashboardWillOpen, object: nil)
        openWindow(id: DashboardWindow.id, value: DashboardWindow.main)
    }

}

struct FloatingSummaryButton: View {
    let store: UsageStore
    var body: some View {
        let desktop = DesktopWidgetController.shared
        Button(desktop.isVisible ? "隐藏桌面悬浮窗" : "显示桌面悬浮窗", systemImage: "macwindow") {
            desktop.toggle(store: store)
        }
    }
}

private struct HealthMenuPopover: View {
    let store: UsageStore
    let permissionStore: PermissionStore
    var isVisible = true
    let accounts: APIAccountStore
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    @AppStorage("codexMeter.appearance") private var appearance = AppAppearance.system.rawValue
    @State private var showPermissionHistory = false
    @State private var permissionsExpanded = false


    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 4) {
                Menu {
                    Button("切换到 Grok Build") { store.selectGrok(true) }
                } label: {
                    brand
                }
                .menuStyle(.borderlessButton).fixedSize().help("切换额度来源")
                Spacer()
                controlButtons
            }

            // Keep one copy of the expandable rows. Adding a scrollbar must not
            // reset disclosure state or start a second task monitor.
            ScrollView {
                sections.padding(.horizontal, 2)
            }
            .frame(maxHeight: 432)
            .scrollBounceBehavior(.basedOnSize)
            FlatDivider()
            HStack(spacing: 10) {
                UsageRefreshStatusView(
                    store: store, compact: true,
                    secondaryInk: DashboardPalette.popoverSecondaryInk
                )
                Spacer(minLength: 0)
                Button { openDashboard() } label: {
                    Label("打开详情", systemImage: "arrow.up.forward.app")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .fixedSize(horizontal: true, vertical: false)
                .help("打开用量详情")
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .frame(width: 320, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear { permissionsExpanded = permissionStore.newCount > 0 }
        .task(id: isVisible) {
            guard isVisible else { return }
            await accounts.refreshMenu()
        }
        .onChange(of: permissionStore.newCount) { _, count in
            if count > 0 { permissionsExpanded = true }
        }
    }

    private var sections: some View {
        VStack(alignment: .leading, spacing: 8) {
            MenuQuotaSummary(snapshot: store.snapshot, velocity: store.measuredVelocity?.percentPerHour)
                .padding(.horizontal, 12).padding(.vertical, 10)
                .background(DashboardPalette.canvas, in: RoundedRectangle(cornerRadius: 14))
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("今日 Token").font(.caption).foregroundStyle(DashboardPalette.secondaryInk)
                    Text(UsageFormatters.tokens(store.snapshot.today.total))
                        .font(.system(size: 16, weight: .semibold, design: .rounded)).monospacedDigit()
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .help("本机今日记录 · 非缓存输入 \(UsageFormatters.tokens(store.snapshot.today.uncachedInput)) · 缓存输入 \(UsageFormatters.tokens(store.snapshot.today.cachedInputPortion)) · 输出 \(UsageFormatters.tokens(store.snapshot.today.output))。缓存已包含在合计中。")
                Divider().frame(height: 26)
                ReplySpeedView(samples: store.snapshot.replySpeedSamples, layout: .menu, isVisible: isVisible)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 10).padding(.vertical, 3)
            FlatDivider()

            TaskMonitorView(store: store, compact: true, isVisible: isVisible) {
                TaskMonitorNavigation.shared.requested = true
                openDashboard()
            }
            if permissionStore.newCount > 0 || showPermissionHistory {
                FlatDivider()
                DisclosureGroup(isExpanded: $permissionsExpanded) {
                    PermissionCenterView(store: permissionStore, showsHeader: false)
                        .padding(.top, 8)
                } label: {
                    Label(permissionStore.newCount > 0 ? "\(permissionStore.newCount) 条请求需要关注" : "权限请求记录",
                          systemImage: "exclamationmark.shield")
                        .font(.caption).foregroundStyle(permissionStore.newCount > 0 ? DashboardPalette.ink : DashboardPalette.popoverSecondaryInk)
                }
            }
            if !accounts.menuAccounts.isEmpty || accounts.loadError != nil {
                APIMenuSummary(accounts: accounts)
            }

            if let report = store.snapshot.currentUsageComparison(), report.isSpike, let project = report.leadingProject {
                Button {
                    UsageComparisonPresentation.shared.show(report, in: store)
                    openDashboard()
                } label: {
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("本机用量较昨日同期 +\(UsageFormatters.tokens(report.totals.change))")
                                .font(.callout.weight(.semibold))
                            Text("\(project.name) +\(UsageFormatters.tokens(project.totals.change)) · 截至 \(report.cutoffLabel)")
                                .font(.caption).foregroundStyle(DashboardPalette.popoverSecondaryInk)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 4)
                        Image(systemName: "chevron.right").font(.caption.weight(.semibold))
                    }
                    .padding(8)
                    .background(DashboardPalette.hover, in: RoundedRectangle(cornerRadius: 8))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("查看本机 Token 用量变化最大的项目、模型和时段")
            }
        }
    }

    private var brand: some View {
        HStack(spacing: 6) {
            Image(systemName: "waveform.path.ecg").foregroundStyle(DashboardPalette.ink)
            Text("Codex Health").foregroundStyle(DashboardPalette.ink)
        }
        .font(.system(size: 13, weight: .semibold))
    }

    private var controlButtons: some View {
        HStack(spacing: 4) {
            Button {
                Task {
                    async let local: Void = store.refresh(userInitiated: true)
                    async let apis: Void = accounts.refreshMenu(force: true)
                    _ = await (local, apis)
                }
            } label: {
                PopoverControlIcon(systemName: "arrow.clockwise")
            }
            .disabled(store.isRefreshing || accounts.menuAccounts.contains { accounts.sessions[$0.id]?.isRefreshing == true })
            .keyboardShortcut("r", modifiers: .command)
            .help("刷新本机记录及 API 数据（⌘R）")
            .accessibilityLabel("刷新本机记录及 API 数据")
            Button { openSettings() } label: {
                PopoverControlIcon(systemName: "gearshape")
            }
            .help("偏好设置")
            .accessibilityLabel("打开偏好设置")
            Menu {
                Picker("外观", selection: $appearance) {
                    ForEach(AppAppearance.allCases) { Text($0.title).tag($0.rawValue) }
                }
                FloatingSummaryButton(store: store)
                Button("权限请求记录") {
                    showPermissionHistory = true
                    permissionsExpanded = true
                }
                Divider()
                Button("重新读取全部记录") {
                    Task { await store.refresh(force: true, userInitiated: true) }
                }.disabled(store.isRefreshing || store.context == nil)
                Divider()
                Button("退出") { NSApplication.shared.terminate(nil) }
            } label: {
                PopoverControlIcon(systemName: "ellipsis")
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("更多")
            .accessibilityLabel("更多操作")
        }.buttonStyle(.plain)
    }

    private func openDashboard() {
        NotificationCenter.default.post(name: .codexHealthDashboardWillOpen, object: nil)
        openWindow(id: DashboardWindow.id, value: DashboardWindow.main)
    }
}

private struct PopoverControlIcon: View {
    let systemName: String
    @Environment(\.isEnabled) private var isEnabled
    @State private var isHovered = false

    var body: some View {
        Image(systemName: systemName)
            .frame(width: 20, height: 20)
            .frame(width: 28, height: 28)
            .background {
                RoundedRectangle(cornerRadius: 6)
                    .fill(DashboardPalette.ink.opacity(isHovered && isEnabled ? 0.08 : 0))
            }
            .contentShape(Rectangle())
            .onHover { isHovered = $0 }
    }
}

private struct UsageRefreshFeedbackView: View {
    let feedback: UsageRefreshFeedback
    var secondaryInk: Color = DashboardPalette.secondaryInk

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Label(feedback.message, systemImage: symbol)
            Text("手动检查于 \(feedback.checkedAt.formatted(date: .abbreviated, time: .standard))")
            if let detail = feedback.detail {
                Text(detail).lineLimit(2).help(detail)
            }
        }
        .font(.caption2).foregroundStyle(secondaryInk)
        .fixedSize(horizontal: false, vertical: true)
        .help("\(feedback.message)。检查时间表示本轮刷新完成，额度以实际采样时间为准。")
    }

    private var symbol: String {
        switch feedback.outcome {
        case .newSample: "checkmark.circle"
        case .noNewSample: "clock"
        case .incomplete, .failed: "exclamationmark.triangle"
        }
    }
}

struct ReplySpeedView: View {
    enum Layout { case detail, row, metric, menu }
    let samples: [ReplySpeedSample]
    var layout: Layout = .detail
    var isVisible = true
    var secondaryInk: Color = DashboardPalette.secondaryInk

    var body: some View {
        Group {
            if isVisible {
                TimelineView(.explicit(RecentReplySpeed.refreshDates(samples))) { context in
                    content(at: context.date)
                }
            } else {
                content(at: .now)
            }
        }
    }

    private func content(at date: Date) -> some View {
        let speed = RecentReplySpeed.summarize(samples, now: date)
        return Group {
            switch layout {
            case .menu:
                VStack(alignment: .leading, spacing: 3) {
                    Text("回复速度 · 15 分钟").font(.caption).foregroundStyle(secondaryInk)
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text(speed.map { $0.tokensPerSecond.formatted(.number.precision(.fractionLength(1))) } ?? "—")
                            .font(.system(size: 16, weight: .semibold, design: .rounded)).monospacedDigit()
                        Text("tokens/s").font(.caption).foregroundStyle(secondaryInk)
                    }
                }
                .lineLimit(1).minimumScaleFactor(0.85)
                .help(speed.map { "\($0.sampleCount) 个有效轮次" } ?? "近 15 分钟暂无有效样本")
            case .metric:
                VStack(alignment: .leading, spacing: 8) {
                    Text("平均回复速度").font(.caption).foregroundStyle(secondaryInk)
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text(speed.map { $0.tokensPerSecond.formatted(.number.precision(.fractionLength(1))) } ?? "—")
                            .font(.system(size: 28, weight: .medium)).monospacedDigit()
                        Text("tokens/s").font(.caption).foregroundStyle(secondaryInk)
                    }
                    Text(speed.map { "近 15 分钟 · \($0.sampleCount) 个有效轮次" } ?? "近 15 分钟暂无样本")
                        .font(.caption).foregroundStyle(secondaryInk)
                }
            case .row:
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(speed == nil ? "近 15 分钟回复速度" : "平均回复速度")
                            .foregroundStyle(secondaryInk)
                        Spacer()
                        Text(speed.map { UsageFormatters.replySpeed($0.tokensPerSecond) } ?? "暂无样本")
                            .monospacedDigit()
                    }.font(.callout)
                    if let speed {
                        Text("近 15 分钟 · \(speed.sampleCount) 个有效轮次" + (speed.sampleCount == 1 ? " · 样本较少" : ""))
                            .font(.caption2).foregroundStyle(secondaryInk)
                    }
                }
            case .detail:
                VStack(alignment: .leading, spacing: 4) {
                    Text("近 15 分钟平均回复速度").font(.caption).foregroundStyle(secondaryInk)
                    Text(speed.map { UsageFormatters.replySpeed($0.tokensPerSecond) } ?? "暂无样本")
                        .font(.callout.weight(.semibold)).monospacedDigit()
                    Text("含思考、工具执行与等待").font(.caption2).foregroundStyle(secondaryInk)
                }
            }
        }
        .help("近 15 分钟完成轮次的输出 token 总数 ÷ 轮次总耗时。含思考、工具执行与等待，空闲间隔不计入；缺少可靠用量或完成标记的轮次不计入。")
    }
}

private struct MenuRow: View {
    let icon: String
    let title: String
    let shortcut: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: icon).frame(width: 18).foregroundStyle(DashboardPalette.ink)
                Text(title).foregroundStyle(DashboardPalette.ink)
                Spacer()
                Text(shortcut).font(.caption).foregroundStyle(DashboardPalette.secondaryInk)
            }
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct UsageTrendView: View {
    let records: [UsageRecord]
    @State private var dimension = "全部"
    @State private var selection = "全部"
    @State private var granularity = "按天"
    var body: some View {
        let options = dimension == "模型" ? Array(Set(records.map(\.model))).sorted() : Array(Set(records.map(\.project))).sorted()
        let selected = selection == "全部" || dimension == "全部" ? records : records.filter { dimension == "模型" ? $0.model == selection : $0.project == selection }
        let filtered = granularity == "按小时"
            ? selected.filter { $0.date >= .now.addingTimeInterval(-24 * 3_600) }
            : selected
        let buckets = Dictionary(grouping: filtered, by: bucketStart).map { DailyUsage(date: $0.key, tokens: $0.value.reduce(0) { $0 + $1.tokens }) }.sorted { $0.date < $1.date }
        let maximum = max(1, buckets.map(\.tokens).max() ?? 1)
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(granularity == "按小时" ? "近 24 小时趋势" : "近 7 天趋势").font(.callout.weight(.semibold))
                Spacer()
                Picker("粒度", selection: $granularity) { Text("按天").tag("按天"); Text("按小时").tag("按小时") }
                    .pickerStyle(.segmented).frame(width: 110)
                Picker("维度", selection: $dimension) { Text("全部").tag("全部"); Text("模型").tag("模型"); Text("项目").tag("项目") }
                    .pickerStyle(.segmented).frame(width: 150)
                if dimension != "全部" { Picker("筛选", selection: $selection) { Text("全部").tag("全部"); ForEach(options, id: \.self) { Text($0).tag($0) } }.frame(width: 120) }
            }
            HStack(alignment: .bottom, spacing: 7) {
                ForEach(buckets, id: \.date) { day in
                    VStack(spacing: 3) {
                        RoundedRectangle(cornerRadius: 2)
                            .fill(DashboardPalette.chart)
                            .frame(height: max(4, 40 * CGFloat(day.tokens) / CGFloat(maximum)))
                        Text(granularity == "按小时" ? day.date.formatted(.dateTime.hour()) : day.date.formatted(.dateTime.weekday(.narrow)))
                            .font(.caption2).foregroundStyle(DashboardPalette.secondaryInk)
                    }.frame(maxWidth: .infinity)
                }
            }.frame(height: 60)
        }
        .onChange(of: dimension) { _, _ in selection = "全部" }
    }

    private func bucketStart(_ record: UsageRecord) -> Date {
        if granularity == "按小时" {
            return Calendar.current.dateInterval(of: .hour, for: record.date)?.start ?? record.date
        }
        return Calendar.current.startOfDay(for: record.date)
    }
}

private struct TokenBreakdownView: View {
    let usage: TokenUsage
    let sessions: Int
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("今日 Token").font(.callout.weight(.semibold))
            Text("非缓存输入 \(UsageFormatters.tokens(usage.uncachedInput)) · 缓存输入 \(UsageFormatters.tokens(usage.cachedInputPortion)) · 输出 \(UsageFormatters.tokens(usage.output))")
            Text("合计 \(UsageFormatters.tokens(usage.total)) · \(sessions) 个会话；推理已包含在输出中")
                .foregroundStyle(DashboardPalette.secondaryInk)
        }.font(.caption)
    }
}

struct MenuQuotaSummary: View {
    let snapshot: UsageSnapshot
    let velocity: Double?
    var showsOtherQuotas = true
    private let secondary = DashboardPalette.popoverSecondaryInk

    var body: some View {
        let now = Date.now
        let rate = snapshot.sevenDayRate
        let sample = QuotaSampleState(percent: rate?.usedPercent, sampledAt: snapshot.mainRateSampledAt,
                                      resetsAt: rate?.resetsAt, now: now)
        let runway = snapshot.quotaRunway(measuredVelocity: velocity, at: now)
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 13) {
                QuotaGauge(sample: sample, diameter: 74,
                           caption: rate?.windowMinutes == 300 ? "5 小时剩余" : "7 天剩余")
                VStack(alignment: .leading, spacing: 6) {
                    if let rate, sample.recordedPercent != nil {
                        if case let .estimated(hours, _) = runway {
                            let estimate = RunwayProjection(hours: hours, now: now, reset: rate.resetsAt)
                            Text("预计可用 \(RunwayProjection.days(hours))")
                                .font(.system(size: 15, weight: .semibold)).monospacedDigit()
                            HStack(spacing: 4) {
                                Image(systemName: estimate.sufficient ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                    .foregroundStyle(DashboardPalette.quotaColor(estimate.sufficient ? .green : .yellow))
                                Text(estimate.difference)
                            }
                            .foregroundStyle(DashboardPalette.ink)
                            .help(estimate.status(now: now, reset: rate.resetsAt) + "，按每天 10 小时估算")
                        } else {
                            Text(sample.isStale ? "上次记录" : runway.summary).font(.callout.weight(.semibold))
                        }
                        Text("\(resetLabel(rate.resetsAt)) 重置").foregroundStyle(secondary)
                    } else {
                        Text("等待额度更新").font(.callout.weight(.semibold))
                        Text("刷新后查看本周剩余额度").foregroundStyle(secondary)
                    }
                }
                .font(.callout).lineLimit(1).minimumScaleFactor(0.85)
                .help(sample.description + "。预计天数按每天使用 10 小时计算。")
            }
            if !showsOtherQuotas {
                HStack {
                    if let time = sample.sampledAt, sample.recordedRemaining != nil {
                        Text("采样于 \(time.formatted(.dateTime.month().day().hour().minute())) · 非实时")
                    } else {
                        Text(sample.description)
                    }
                    Spacer(minLength: 0)
                    if runway.hours != nil { Text("每天 10 小时") }
                }.font(.caption2).foregroundStyle(secondary).lineLimit(1).minimumScaleFactor(0.8)
            }
            if showsOtherQuotas, let quota = snapshot.skydiveQuota {
                switch quota.kind {
                case .shared:
                    quotaLine("Skydive · 共享", period: "5 小时", window: quota.fiveHour, date: quota.sampledAt)
                        .help("与 Codex 共享 5 小时和 7 天额度，7 天剩余见上方。")
                case .independent:
                    if let window = quota.fiveHour {
                        quotaLine("Skydive", period: "5 小时", window: window, date: quota.sampledAt)
                    }
                    if quota.weekly != nil || quota.fiveHour == nil {
                        quotaLine("Skydive", period: "7 天", window: quota.weekly, date: quota.sampledAt)
                    }
                case .unspecifiedSeat:
                    Text("Skydive · 仅 Premium 席位共享额度").font(.caption).foregroundStyle(secondary)
                }
            }
            if showsOtherQuotas, let spark = snapshot.sparkRate {
                quotaLine("Spark", period: "7 天", window: spark, date: snapshot.sparkRateSampledAt)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func resetLabel(_ date: Date) -> String {
        date.formatted(.dateTime.month().day().weekday(.abbreviated).hour().minute().locale(Locale(identifier: "zh_CN")))
    }

    private func quotaLine(_ name: String, period: String, window: RateWindow?, date: Date?) -> some View {
        let sample = QuotaSampleState(percent: window?.usedPercent, sampledAt: date, resetsAt: window?.resetsAt, now: .now)
        return HStack(spacing: 5) {
            Text(name).fontWeight(.medium)
            Spacer(minLength: 0)
            if let remaining = sample.recordedRemaining, let reset = window?.resetsAt {
                Text("\(period) \(sample.isStale ? "上次" : "")剩余 \(remaining)%").monospacedDigit()
                Text(reset, format: Calendar.current.isDateInToday(reset) ? .dateTime.hour().minute() : .dateTime.month().day().hour().minute())
                    .foregroundStyle(secondary)
                Text("重置").foregroundStyle(secondary)
            } else {
                Text(window == nil ? "暂无额度数据" : "待更新").foregroundStyle(secondary)
            }
        }
        .font(.caption).lineLimit(1).minimumScaleFactor(0.85)
        .help(sample.description)
    }
}

private struct PredictionView: View {
    let window: RateWindow
    let velocity: RateVelocity?
    @AppStorage(ForecastDurationUnit.preferenceKey) private var durationUnit = ForecastDurationUnit.hours.rawValue
    var body: some View {
        let resetHours = max(0, window.resetsAt.timeIntervalSinceNow / 3_600)
        let elapsedHours = max(0.1, Double(window.windowMinutes) / 60 - resetHours)
        let fallbackRate = window.usedPercent / elapsedHours
        let rate = velocity?.percentPerHour ?? fallbackRate
        let remaining = rate > 0 ? (100 - window.usedPercent) / rate : nil
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("用量预测").font(.callout.weight(.semibold))
                Spacer()
                Picker("时间单位", selection: $durationUnit) {
                    ForEach(ForecastDurationUnit.allCases) { Text($0.title).tag($0.rawValue) }
                }
                .pickerStyle(.segmented).labelsHidden().frame(width: 110)
            }
            Text(remaining.map { "预计还能使用 \(UsageFormatters.duration(hours: $0, unit: ForecastDurationUnit(rawValue: durationUnit) ?? .hours))" } ?? "样本不足，暂不预测")
            if remaining != nil {
                Text(UsageFormatters.forecastDayHint).font(.caption2)
            }
            if let remaining {
                let now = Date.now
                Text(RunwayProjection(hours: remaining, now: now, reset: window.resetsAt).status(now: now, reset: window.resetsAt))
                    .foregroundStyle(DashboardPalette.ink)
            }
            Text(velocity.map { "按近 \($0.description) 小时额度变化加权估算" } ?? "样本不足，使用额度周期平均速度估算")
                .font(.caption2).foregroundStyle(DashboardPalette.secondaryInk)
        }.font(.caption)
    }
}

struct UsageCard: View {
    let title: String
    let value: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption)
                .foregroundStyle(DashboardPalette.secondaryInk)
            Text(UsageFormatters.tokens(value))
                .font(.title3.weight(.semibold))
                .monospacedDigit()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 10)
    }
}
