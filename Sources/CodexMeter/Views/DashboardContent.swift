import SwiftUI

struct DashboardContent: View {
    let snapshot: UsageSnapshot
    let errorMessage: String?
    let isRefreshing: Bool
    @AppStorage("codexMeter.tokenBreakdownRange") private var tokenRange = "today"
    let measuredVelocity: Double?
    let quotaMessage: String
    let chooseFolder: () -> Void
    var retry: (() -> Void)? = nil
    var showAPIAccount: ((UUID) -> Void)? = nil
    var accounts: APIAccountStore = .shared
    var navigate: ((String) -> Void)? = nil
    var showProject: ((String) -> Void)? = nil

    private var rate: RateWindow? { snapshot.currentSevenDayRate() }
    private var health: QuotaHealth {
        .evaluate(rate: rate, percentPerHour: QuotaHealth.velocity(rate: rate, measured: measuredVelocity))
    }

    var body: some View {
        TimelineView(.explicit([Date.now] + snapshot.quotaDisplayDeadlines)) { _ in content }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .firstTextBaseline) {
                DashboardTitle(title: "健康报告", subtitle: headerDetail)
                Spacer()
                QuotaHealthBadge(health: health)
            }

            if errorMessage != nil || (!isRefreshing && snapshot.fileCount == 0) {
                recoveryPanel
            }

            if snapshot.fileCount > 0 {
                usageOverview
            } else if snapshot.sevenDayRate != nil || snapshot.skydiveQuota != nil || snapshot.sparkRate != nil {
                DashboardPanel {
                    QuotaSummary(snapshot: snapshot, quotaMessage: quotaMessage, velocity: measuredVelocity)
                }
            } else if isRefreshing {
                ProgressView("正在读取本机用量…")
                    .frame(maxWidth: .infinity, minHeight: 160)
            }
            if let showAPIAccount {
                APIOverview(accounts: accounts, showDetails: showAPIAccount)
            }
            if snapshot.fileCount > 0 {
                usageDetails
            }
        }
    }

    @ViewBuilder private var usageOverview: some View {
        DashboardPanel {
            HStack(alignment: .center, spacing: 20) {
                QuotaSummary(snapshot: snapshot, quotaMessage: quotaMessage, velocity: measuredVelocity)
                    .frame(minWidth: 304, maxWidth: 360, alignment: .leading)
                Divider()
                VStack(alignment: .leading, spacing: 12) {
                    HStack(alignment: .top, spacing: 12) {
                        SummaryMetric(title: "今日 Token", value: UsageFormatters.tokens(snapshot.today.total),
                                      detail: ioSummary(snapshot.today))
                            .frame(maxWidth: .infinity, alignment: .leading)
                        SummaryMetric(title: "近 7 天", value: UsageFormatters.tokens(snapshot.lastSevenDays.total),
                                      detail: ioSummary(snapshot.lastSevenDays))
                            .frame(maxWidth: .infinity, alignment: .leading)
                        SummaryMetric(title: "本月", value: UsageFormatters.tokens(snapshot.thisMonth.total),
                                      detail: ioSummary(snapshot.thisMonth))
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    FlatDivider()
                    ReplySpeedView(samples: snapshot.replySpeedSamples, layout: .row,
                                   secondaryInk: DashboardPalette.secondaryInk)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }

        HStack(alignment: .top, spacing: 16) {
            DashboardPanel {
                UsageTrendCard(snapshot: snapshot, navigate: navigate)
                    .frame(maxHeight: .infinity, alignment: .top)
            }
            DashboardPanel {
                ProjectCard(projects: snapshot.topProjects, total: snapshot.lastSevenDays.total,
                            navigate: navigate, showProject: showProject)
                    .frame(maxHeight: .infinity, alignment: .topLeading)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var usageDetails: some View {
        HStack(alignment: .top, spacing: 16) {
            DashboardPanel {
                VStack(alignment: .leading, spacing: 16) {
                    TokenUsageBreakdownView(usage: breakdownUsage, title: "Token 构成", selectedRange: $tokenRange)
                    FlatDivider()
                    HStack {
                        MetricRow("总输入（含缓存）", UsageFormatters.tokens(breakdownUsage.input))
                        MetricRow("总输出", UsageFormatters.tokens(breakdownUsage.output))
                    }
                }
                .frame(maxHeight: .infinity, alignment: .topLeading)
            }
            DashboardPanel {
                ModelCard(models: snapshot.topModels, weeklyTotal: snapshot.lastSevenDays.total, navigate: navigate)
                    .frame(maxHeight: .infinity, alignment: .topLeading)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        DashboardPanel { DeviceUsageSummary(snapshot: snapshot) }
        MetricsCard(snapshot: snapshot).padding(.horizontal, 4)
    }

    private func ioSummary(_ usage: TokenUsage) -> String {
        "入 \(UsageFormatters.tokens(usage.input)) · 出 \(UsageFormatters.tokens(usage.output))"
    }

    private var headerDetail: String {
        let scope = "本机 Token 与账户额度"
        guard let lastUpdated = snapshot.lastUpdated else { return scope }
        return "\(scope) · 最近记录 \(lastUpdated.formatted(.relative(presentation: .named)))"
    }

    private var recoveryPanel: some View {
        DashboardPanel {
            VStack(alignment: .leading, spacing: 12) {
                Label(recoveryTitle, systemImage: errorMessage != nil ? "exclamationmark.triangle" : "folder.badge.questionmark")
                    .foregroundStyle(DashboardPalette.quotaColor(.yellow))
                    .font(.callout.weight(.semibold))
                Text(recoveryDetail)
                    .font(.caption).foregroundStyle(DashboardPalette.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                if errorMessage != nil && snapshot.fileCount > 0 {
                    Label("下方为上次读取的统计，恢复访问后请重试。", systemImage: "clock")
                        .font(.callout).foregroundStyle(DashboardPalette.secondaryInk)
                }
                HStack(spacing: 10) {
                    Button(snapshot.dataPath.isEmpty ? "选择 Codex 数据目录…" : "重新选择目录…", action: chooseFolder)
                        .buttonStyle(.borderedProminent)
                        .disabled(isRefreshing)
                    if let retry, !snapshot.dataPath.isEmpty {
                        Button(isRefreshing ? "正在读取…" : "重试读取", action: retry)
                            .buttonStyle(.bordered)
                            .disabled(isRefreshing)
                    }
                }
            }
        }
    }

    private var recoveryTitle: String {
        if errorMessage != nil { return "用量读取需要处理" }
        if snapshot.dataPath.isEmpty { return "选择 Codex 数据目录" }
        return snapshot.dataDirectoryExists ? "尚未找到会话记录" : "无法访问 Codex 数据目录"
    }

    private var recoveryDetail: String {
        if let errorMessage { return errorMessage }
        if snapshot.dataPath.isEmpty {
            return "请选择 Codex 主目录或会话目录，授权后即可在本机统计用量。"
        }
        if snapshot.dataDirectoryExists {
            return "未在 \(snapshot.dataPath) 找到会话记录。请确认所选目录，或在 Codex 完成一次对话后重试。"
        }
        return "无法访问 \(snapshot.dataPath)。请确认目录仍然存在，或重新选择目录恢复读取。"
    }

    private var breakdownUsage: TokenUsage {
        switch tokenRange {
        case "week": snapshot.lastSevenDays
        case "month": snapshot.thisMonth
        default: snapshot.today
        }
    }
}

/// Local token records and account quota have different units and coverage.
/// No per-device token total is present in the current data source.
private struct DeviceUsageSummary: View {
    let snapshot: UsageSnapshot

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("跨设备用量").font(.headline)
            HStack(alignment: .top, spacing: 32) {
                VStack(alignment: .leading, spacing: 8) {
                    Label("其他设备 Token", systemImage: "desktopcomputer")
                        .font(.caption).foregroundStyle(DashboardPalette.secondaryInk)
                    Text("未同步").font(.title3.weight(.medium))
                    Text("尚未接入其他电脑的用量记录")
                        .font(.caption).foregroundStyle(DashboardPalette.secondaryInk)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                VStack(alignment: .leading, spacing: 8) {
                    Text("账户 7 天已用额度").font(.caption).foregroundStyle(DashboardPalette.secondaryInk)
                    if let rate = snapshot.currentSevenDayRate(), rate.windowMinutes == 10_080 {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text("\(rate.usedPercent.formatted(.number.precision(.fractionLength(0...1))))%")
                                .font(.title3.weight(.medium)).monospacedDigit()
                            Text("（其他设备：暂无统计）")
                                .font(.caption).foregroundStyle(DashboardPalette.secondaryInk)
                                .help("账户额度是合计，本机数据没有按设备拆分的额度；不能从本机 Token 换算出其他设备百分比。")
                        }
                        Text(snapshot.mainRateIsCached ? "含其他设备 · 有效缓存采样 · 非实时" : "含其他设备 · 额度采样 · 非实时")
                            .font(.caption).foregroundStyle(DashboardPalette.secondaryInk)
                    } else {
                        Text("等待有效采样").font(.title3.weight(.medium))
                        Text("当前没有可用的账户 7 天额度")
                            .font(.caption).foregroundStyle(DashboardPalette.secondaryInk)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Text("未同步不代表用量为 0。账户额度与本机 Token 口径不同，无法相减推算其他电脑的 Token 消耗。")
                .font(.caption).foregroundStyle(DashboardPalette.secondaryInk)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct QuotaSummary: View {
    let snapshot: UsageSnapshot
    let quotaMessage: String
    let velocity: Double?

    var body: some View {
        let rate = snapshot.sevenDayRate
        let sample = QuotaSampleState(percent: rate?.usedPercent, sampledAt: snapshot.mainRateSampledAt,
                                      resetsAt: rate?.resetsAt, now: .now)
        let runway = snapshot.quotaRunway(measuredVelocity: velocity)
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 20) {
                QuotaGauge(sample: sample, diameter: 96,
                           caption: rate?.windowMinutes == 300 ? "5 小时剩余" : "7 天剩余")
                VStack(alignment: .leading, spacing: 7) {
                    if let rate, sample.recordedRemaining != nil {
                        if sample.isStale {
                            StatusTip(text: "上次记录", icon: "clock", color: DashboardPalette.quotaColor(.yellow))
                        } else if case let .estimated(hours, _) = runway {
                            Text("预计可用 \(RunwayProjection.days(hours))")
                                .font(.title3.weight(.semibold)).monospacedDigit()
                            Text(UsageFormatters.forecastDayHint)
                                .font(.caption).foregroundStyle(DashboardPalette.secondaryInk)
                        } else {
                            Text(runway.summary).font(.headline)
                        }
                        Text("\(rate.resetsAt, format: .dateTime.month().day().weekday().hour().minute()) 重置")
                            .font(.callout).monospacedDigit()
                        if let time = sample.sampledAt {
                            Text("采样于 \(time.formatted(date: .abbreviated, time: .shortened)) · 非实时")
                                .font(.caption).foregroundStyle(DashboardPalette.secondaryInk)
                        }
                    } else {
                        Text("等待额度更新").font(.headline)
                        Text(quotaMessage).font(.callout).foregroundStyle(DashboardPalette.secondaryInk)
                    }
                }
            }
            .help(sample.description)
            if let quota = snapshot.skydiveQuota {
                FlatDivider()
                SkydiveQuotaView(quota: quota)
            }
            if let spark = snapshot.sparkRate {
                QuotaSampleView(title: "Spark 剩余额度", window: spark, sampledAt: snapshot.sparkRateSampledAt, numberSize: 16)
            }
            if snapshot.mainRateIsCached || snapshot.sparkRateIsCached {
                Label("缓存额度", systemImage: "clock.arrow.circlepath")
                    .font(.caption).foregroundStyle(DashboardPalette.secondaryInk)
                    .help("部分额度来自本地有效缓存，获取到新采样后会自动替换")
            }
        }
    }
}

private struct UsageTrendCard: View {
    let snapshot: UsageSnapshot
    let navigate: ((String) -> Void)?
    @AppStorage(TrendChartStyle.preferenceKey) private var chartStyle = TrendChartStyle.bars.rawValue
    private var days: [DailyUsage] { snapshot.dailyUsage.sorted { $0.date < $1.date }.suffix(7) }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .firstTextBaseline) {
                DashboardSectionLink(title: "使用趋势", page: "使用趋势", navigate: navigate)
                Spacer()
                Text("近 7 天 · Token").font(.caption).foregroundStyle(DashboardPalette.secondaryInk)
                TrendChartPicker(selection: $chartStyle)
            }
            if days.isEmpty {
                ContentUnavailableView("暂无趋势样本", systemImage: "chart.bar.xaxis")
                    .frame(maxWidth: .infinity, minHeight: 150)
            } else {
                UsageTrendChart(samples: days.map { TrendPoint(date: $0.date, tokens: $0.tokens) }, hourly: false,
                                style: TrendChartStyle(rawValue: chartStyle) ?? .bars)
                    .frame(height: 148)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct DashboardSectionLink: View {
    let title: String
    let page: String
    let navigate: ((String) -> Void)?

    var body: some View {
        if let navigate {
            Button { navigate(page) } label: {
                HStack(spacing: 6) {
                    Text(title).font(.headline)
                    Image(systemName: "chevron.right").font(.caption.bold())
                        .foregroundStyle(DashboardPalette.secondaryInk)
                }
                .frame(minHeight: 26).contentShape(Rectangle())
            }
            .foregroundStyle(DashboardPalette.accent)
            .buttonStyle(DashboardRowStyle())
            .help("查看\(page) · 近 7 天")
            .accessibilityLabel("查看\(page)")
        } else {
            Text(title).font(.headline)
        }
    }
}

private struct ModelCard: View {
    let models: [ModelUsage]
    let weeklyTotal: Int
    let navigate: ((String) -> Void)?
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                DashboardSectionLink(title: "模型与效率", page: "模型与效率", navigate: navigate)
                Spacer()
                Text("近 7 天").font(.caption).foregroundStyle(DashboardPalette.secondaryInk)
            }
            if models.isEmpty { Text("暂无模型记录").font(.caption).foregroundStyle(DashboardPalette.secondaryInk) }
            ForEach(models.prefix(3), id: \.name) { model in
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text(model.name).lineLimit(1).truncationMode(.middle).help(model.name)
                        Spacer()
                        Text(UsageFormatters.tokens(model.tokens)).monospacedDigit()
                    }.font(.callout)
                    ProgressView(value: Double(model.tokens), total: Double(max(1, weeklyTotal))).tint(DashboardPalette.progress)
                    Text("\(model.requests) 个有效轮次 · \(model.averageTurnSeconds.map { "平均 \(UsageFormatters.turnDuration(seconds: $0))" } ?? "暂无耗时样本")")
                        .font(.caption2).foregroundStyle(DashboardPalette.secondaryInk)
                }
            }
        }.frame(maxWidth: .infinity, alignment: .topLeading)
    }
}

private struct MetricsCard: View {
    let snapshot: UsageSnapshot
    var body: some View {
        HStack(alignment: .top, spacing: 24) {
            MetricRow("本机记录", "\(snapshot.fileCount) 个文件")
            MetricRow("当前上下文", snapshot.contextWindow > 0 ? "\(UsageFormatters.tokens(snapshot.currentContextUsed)) / \(UsageFormatters.tokens(snapshot.contextWindow))" : "暂无")
            MetricRow("会话", "\(snapshot.sessionCount) 个")
        }
    }
}

private struct ProjectCard: View {
    let projects: [ProjectUsage]
    let total: Int
    let navigate: ((String) -> Void)?
    let showProject: ((String) -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                DashboardSectionLink(title: "活跃项目", page: "项目与用量", navigate: navigate)
                Spacer()
                Text("近 7 天").font(.caption).foregroundStyle(DashboardPalette.secondaryInk)
            }
            if projects.isEmpty { Text("暂无项目记录").font(.caption).foregroundStyle(DashboardPalette.secondaryInk) }
            ForEach(projects.prefix(4), id: \.path) { item in
                if let showProject {
                    Button { showProject(item.path) } label: { row(item) }
                        .buttonStyle(DashboardRowStyle())
                        .accessibilityLabel("查看 \(item.name) 的用量记录")
                        .accessibilityValue("\(UsageFormatters.tokens(item.tokens)) Token，占比 \(UsageFormatters.percentage(Double(item.tokens) / Double(max(1, total))))")
                        .help(item.path.isEmpty ? "查看未归属路径的记录" : item.path)
                } else {
                    row(item)
                }
            }
        }.frame(maxWidth: .infinity, alignment: .topLeading)
    }

    private func row(_ item: ProjectUsage) -> some View {
        let share = Double(item.tokens) / Double(max(1, total))
        return HStack(spacing: 8) {
            Image(systemName: "folder.fill").foregroundStyle(DashboardPalette.accent)
            Text(item.name).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 0)
            ProgressView(value: min(1, share)).frame(width: 60).accessibilityHidden(true)
            Text(UsageFormatters.percentage(share))
                .foregroundStyle(DashboardPalette.secondaryInk).frame(width: 48, alignment: .trailing)
            Text(UsageFormatters.tokens(item.tokens)).fontWeight(.medium).frame(minWidth: 54, alignment: .trailing)
            if showProject != nil {
                Image(systemName: "chevron.right").font(.caption2.bold()).foregroundStyle(DashboardPalette.secondaryInk)
            }
        }
        .font(.callout).monospacedDigit().frame(minHeight: 34)
    }
}
