import SwiftUI
import WidgetKit

#if !CODEX_HEALTH_WIDGET_PREVIEW
@main
struct CodexMeterWidgetBundle: WidgetBundle {
    var body: some Widget {
        CodexMeterWidget()
    }
}
#endif

struct CodexMeterWidget: Widget {
    let kind = WidgetUsageCache.kind

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: UsageProvider()) { entry in
            CodexMeterWidgetView(entry: entry)
        }
        .configurationDisplayName("Codex Health")
        .description("跟随主应用显示 Codex 或 Grok Build 额度。")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

struct UsageEntry: TimelineEntry {
    let date: Date
    let usage: WidgetUsageData?
}

private struct UsageProvider: TimelineProvider {
    func placeholder(in context: Context) -> UsageEntry {
        let now = Date.now
        return UsageEntry(date: now, usage: .init(
            todayTokens: 59_400,
            weekTokens: 235_000,
            monthTokens: 861_000,
            contextTokens: 59_400,
            contextLimit: 258_400,
            ratePercent: 16,
            rateWindowMinutes: 10_080,
            updatedAt: now, sampledAt: now, rateResetsAt: now.addingTimeInterval(86_400)
        ))
    }

    func getSnapshot(in context: Context, completion: @escaping (UsageEntry) -> Void) {
        completion(context.isPreview ? placeholder(in: context) : loadEntry())
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<UsageEntry>) -> Void) {
        let entry = loadEntry()
        let schedule = WidgetTimelineSchedule(usage: entry.usage, now: entry.date)
        let entries = schedule.dates.map { UsageEntry(date: $0, usage: entry.usage) }
        completion(Timeline(entries: entries, policy: .after(schedule.reloadAt)))
    }

    private func loadEntry() -> UsageEntry {
        let usage = WidgetUsageCache.load()
        return UsageEntry(date: .now, usage: usage)
    }
}

struct CodexMeterWidgetView: View {
    @Environment(\.widgetFamily) private var widgetFamily
    let entry: UsageEntry
    private let familyOverride: WidgetFamily?
    private var family: WidgetFamily { familyOverride ?? widgetFamily }

    init(entry: UsageEntry, family: WidgetFamily? = nil) {
        self.entry = entry
        familyOverride = family
    }

    var body: some View {
        Group {
            if let usage = entry.usage {
                let quota = WidgetQuotaPresentation(usage: usage, at: entry.date)
                if usage.isGrokBuild == true && family == .systemMedium {
                    HStack(spacing: 18) {
                        quotaRing(quota, size: 96)
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text(quota.title).font(.headline).accessibilityHidden(true)
                                statusIcon(quota)
                            }
                            quotaDetails(quota)
                        }.font(.caption).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if usage.isGrokBuild == true {
                    smallContent(quota, incomplete: false)
                } else if family == .systemSmall {
                    smallContent(quota, incomplete: usage.sourceIncomplete == true)
                } else {
                    mediumContent(usage, quota: quota)
                }
            } else {
                emptyContent
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .foregroundStyle(.primary)
        .containerBackground(for: .widget) {
            LinearGradient(colors: [DashboardPalette.surface, DashboardPalette.canvas],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
        }
    }

    private func smallContent(_ quota: WidgetQuotaPresentation, incomplete: Bool) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                Text(quota.title)
                    .font(.system(size: 11, weight: .medium))
                    .lineLimit(1).minimumScaleFactor(0.85)
                    .accessibilityHidden(true)
                Spacer(minLength: 0)
                statusIcon(quota)
            }
            Spacer(minLength: 4)
            quotaRing(quota, size: incomplete ? 52 : 62)
            Spacer(minLength: 4)
            VStack(spacing: 2) {
                quotaDetails(quota)
                if incomplete { sourceIncompleteNotice }
            }
            .font(.system(size: 10))
            .foregroundStyle(.secondary)
        }
    }

    private func mediumContent(_ usage: WidgetUsageData, quota: WidgetQuotaPresentation) -> some View {
        let status = quota.status
        let incomplete = usage.sourceIncomplete == true
        return HStack(alignment: .center, spacing: 12) {
            VStack(spacing: 4) {
                HStack(spacing: 4) {
                    Text(quota.title)
                        .font(.system(size: 11, weight: .medium))
                        .accessibilityHidden(true)
                    if status != .recorded {
                        statusIcon(quota)
                    }
                }
                .lineLimit(1).minimumScaleFactor(0.85)

                quotaRing(quota, size: status == .recorded || status == .low ? 58 : 72)

                VStack(spacing: 2) {
                    quotaDetails(quota)
                }
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
            }
            .frame(width: 113)

            Divider().padding(.vertical, 6)

            VStack(alignment: .leading, spacing: 7) {
                if incomplete {
                    sourceIncompleteNotice
                } else {
                    tokenSourceLabel(usage, isStale: quota.sourceIsStale)
                }

                if incomplete || usage.hasCurrentTokenTotals(at: entry.date) {
                    HStack(alignment: .firstTextBaseline, spacing: 7) {
                        Text("今天").font(.caption).foregroundStyle(.secondary)
                        Text(incomplete ? "—" : compact(usage.todayTokens))
                            .font(.system(size: 24, weight: .bold, design: .rounded))
                            .lineLimit(1).minimumScaleFactor(0.7).monospacedDigit()
                            .accessibilityLabel(incomplete ? "统计未完整读取" : "\(usage.todayTokens.formatted()) Token")
                    }
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        metric("近 7 天", incomplete ? nil : usage.weekTokens)
                        metric("本月", incomplete ? nil : usage.monthTokens)
                    }
                } else {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("等待今日统计").font(.system(size: 13, weight: .medium))
                        Text("打开主应用更新").font(.system(size: 10)).foregroundStyle(.secondary)
                    }
                }

                contextSummary(usage, incomplete: incomplete)
                    .padding(.top, 2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
    }

    @ViewBuilder
    private func tokenSourceLabel(_ usage: WidgetUsageData, isStale: Bool) -> some View {
        if isStale {
            Label("本机 Token · 上次统计", systemImage: "clock")
                .font(.system(size: 11, weight: .medium))
                .lineLimit(1).minimumScaleFactor(0.8)
                .help(usage.updatedAt > entry.date ? "检查时间待校准，打开主应用更新" :
                      "检查于 \(usage.updatedAt.formatted(date: .abbreviated, time: .shortened))，打开主应用更新")
        } else {
            Text("本机 Token").font(.system(size: 11, weight: .medium))
        }
    }

    @ViewBuilder
    private func quotaDetails(_ quota: WidgetQuotaPresentation) -> some View {
        if quota.status == .waitingForCycle {
            Text("等待新周期采样")
        } else if quota.status == .waitingForSample {
            Text("打开主应用同步")
        } else {
            if let reset = quota.sample.resetsAt {
                Text("\(reset, format: .dateTime.month().day().hour().minute()) 重置")
                    .lineLimit(1).minimumScaleFactor(0.8)
            }
            if let date = quota.sample.sampledAt {
                let format: Date.FormatStyle = Calendar.current.isDate(date, inSameDayAs: entry.date)
                    ? .dateTime.hour().minute() : .dateTime.month().day().hour().minute()
                Text("\(quota.status == .stale ? "旧采样" : "采样") \(date, format: format) · 非实时")
                    .lineLimit(1).minimumScaleFactor(0.85)
                    .fontWeight(quota.status == .stale ? .semibold : .regular)
                    .foregroundStyle(quota.status == .stale ? Color.primary : Color.secondary)
                    .help("\(quota.sample.description)\(quota.status == .stale ? " · 打开主应用更新" : "")")
            }
            if case let .estimated(hours, _) = quota.runway, let reset = quota.sample.resetsAt {
                let estimate = RunwayProjection(hours: hours, now: entry.date, reset: reset)
                Text(RunwayProjection.days(hours) + " · 每天 10 小时")
                    .lineLimit(1).minimumScaleFactor(0.78)
                Text((estimate.sufficient ? "够用 · " : "不足 · ") + estimate.difference)
                    .foregroundStyle(estimate.sufficient ? DashboardPalette.quotaColor(.green) : DashboardPalette.quotaColor(.yellow))
                    .fontWeight(.medium).lineLimit(1).minimumScaleFactor(0.78)
            } else if quota.runway != .waiting {
                Text(quota.runway.summary)
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1).minimumScaleFactor(0.85)
            }
        }
    }

    private var emptyContent: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Codex Health", systemImage: "circle.dotted")
                .font(.system(size: 11, weight: .medium))
            Spacer(minLength: 0)
            Text("等待首次同步").font(.headline)
            Text("打开 Codex Health")
                .font(.system(size: 11, weight: .medium))
            Text("选择数据目录并刷新用量")
                .font(.system(size: 10)).foregroundStyle(.secondary)
        }
    }

    private func quotaRing(_ quota: WidgetQuotaPresentation, size: CGFloat) -> some View {
        QuotaGauge(sample: quota.sample, diameter: size, sourceIsStale: quota.sourceIsStale)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(quota.title)
        .accessibilityValue(quota.remainingFraction == nil ? quota.status.help : "\(quota.remainingText)。\(quota.status.help)")
    }

    private func statusIcon(_ quota: WidgetQuotaPresentation) -> some View {
        Image(systemName: quota.status.symbol)
            .font(.system(size: 10, weight: .medium))
            .foregroundStyle(quota.status == .low || quota.status == .recorded ? quota.color : .secondary)
            .accessibilityHidden(true)
            .help(quota.status.help)
    }

    private var sourceIncompleteNotice: some View {
        Label("统计不完整", systemImage: "exclamationmark.circle")
            .font(.system(size: 10, weight: .medium))
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .help("本地用量尚未完整读取；打开主应用检查读取状态。额度采样时间单独显示。")
    }

    @ViewBuilder
    private func contextSummary(_ usage: WidgetUsageData, incomplete: Bool) -> some View {
        if incomplete {
            Text("上下文待完整读取")
                .font(.system(size: 11)).foregroundStyle(.secondary)
        } else if usage.contextLimit > 0 {
            let fraction = max(0, Double(usage.contextTokens) / Double(usage.contextLimit))
            let percentage = fraction.formatted(.percent.precision(.fractionLength(0)))
            let tokenCounts = "\(usage.contextTokens.formatted()) / \(usage.contextLimit.formatted()) Token"
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("上下文 \(percentage)")
                        .font(.system(size: 11, weight: .medium))
                        .layoutPriority(1)
                    Spacer(minLength: 0)
                    Text("\(compact(usage.contextTokens)) / \(compact(usage.contextLimit))")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
                .monospacedDigit()
                .lineLimit(1).minimumScaleFactor(0.8)
                GeometryReader { proxy in
                    Capsule().fill(.secondary.opacity(0.13))
                        .overlay(alignment: .leading) {
                            Capsule().fill(DashboardPalette.progress)
                                .frame(width: proxy.size.width * min(1, fraction))
                        }
                }
                .frame(height: 4)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("上下文")
            .accessibilityValue("\(percentage)，\(tokenCounts)")
            .help("上下文 \(tokenCounts)")
        } else {
            Text("暂无上下文记录")
                .font(.system(size: 11)).foregroundStyle(.secondary)
        }
    }

    private func metric(_ label: String, _ value: Int?) -> some View {
        let fullValue = value.map { "\($0.formatted()) Token" } ?? "统计未完整读取"
        return VStack(alignment: .leading, spacing: 3) {
            Text(label).font(.system(size: 10)).foregroundStyle(.secondary)
            Text(value.map { compact($0) } ?? "—")
                .font(.system(size: 14, weight: .semibold, design: .rounded))
                .monospacedDigit().lineLimit(1).minimumScaleFactor(0.68)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(fullValue)
        .help(fullValue)
    }

    private func compact(_ value: Int) -> String {
        let format = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(0...1)).grouping(.never)
        return switch value {
        case 1_000_000_000...: (Double(value) / 1_000_000_000).formatted(format) + "B"
        case 1_000_000...: (Double(value) / 1_000_000).formatted(format) + "M"
        case 1_000...: (Double(value) / 1_000).formatted(format) + "K"
        default: value.formatted()
        }
    }
}

private struct WidgetQuotaPresentation {
    let sample: QuotaSampleState
    let sourceIsStale: Bool
    let remainingFraction: Double?
    let remainingText: String
    let status: WidgetQuotaStatus
    let title: String
    let color: Color
    let runway: QuotaRunway

    init(usage: WidgetUsageData, at date: Date) {
        sample = usage.quotaSample(at: date)
        sourceIsStale = usage.isStale(at: date)
        let remaining = sample.recordedPercent.map { 100 - $0 }
        remainingFraction = remaining.map { $0 / 100 }
        remainingText = remaining.map { "\(Int($0.rounded()))%" } ?? "—"
        if let remaining {
            status = sourceIsStale || sample.isStale ? .stale : (remaining < 20 ? .low : .recorded)
        } else if let reset = sample.resetsAt, reset <= date {
            status = .waitingForCycle
        } else {
            status = .waitingForSample
        }
        let period = switch usage.rateWindowMinutes {
        case 10_080: "7 天"
        case 300: "5 小时"
        default: ""
        }
        let statusTitle = switch status {
        case .recorded, .low: "\(period)剩余额度"
        case .stale: "\(period)上次剩余"
        case .waitingForCycle: "\(period)额度待更新"
        case .waitingForSample: "等待\(period)额度采样"
        }
        title = usage.isGrokBuild == true ? "Grok Build · " + statusTitle : statusTitle
        let tint = sample.remainingTint
        color = tint == .unknown || status == .stale ? .secondary : DashboardPalette.quotaColor(tint)
        runway = sourceIsStale ? .waiting : QuotaRunway.evaluate(sample: sample, windowMinutes: usage.rateWindowMinutes,
                                                               measuredVelocity: usage.quotaVelocity)
    }
}

private enum WidgetQuotaStatus: Equatable {
    case recorded, low, stale, waitingForCycle, waitingForSample

    var symbol: String {
        switch self {
        case .recorded: "checkmark.circle"
        case .low: "exclamationmark.triangle.fill"
        case .stale: "clock"
        case .waitingForCycle: "arrow.clockwise"
        case .waitingForSample: "hourglass"
        }
    }

    var help: String {
        switch self {
        case .recorded: "本地采样记录，非实时额度"
        case .low: "本地记录的剩余额度低于 20%，非实时额度"
        case .stale: "显示上次记录，数据可能已过期；打开主应用更新"
        case .waitingForCycle: "上个额度周期已结束，等待新周期采样"
        case .waitingForSample: "尚无有效额度采样；打开主应用同步"
        }
    }
}
