import SwiftUI

/// Shared quota display for dashboard, popover and desktop windows.
struct QuotaSampleView: View {
    let title: String
    let window: RateWindow?
    let sampledAt: Date?
    var numberSize: CGFloat = 28
    var secondaryInk: Color = DashboardPalette.secondaryInk
    var showsResetTime = false
    var compactMetadata = false

    var body: some View {
        TimelineView(.explicit([Date.now] + QuotaSampleState.deadlines(sampledAt: sampledAt, resetsAt: window?.resetsAt))) { context in
            let sample = QuotaSampleState(percent: window?.usedPercent, sampledAt: sampledAt, resetsAt: window?.resetsAt, now: context.date)
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Text(title).font(.caption).foregroundStyle(secondaryInk)
                    if sample.isStale && sample.recordedRemaining != nil {
                        sampleBadge("上次记录", icon: "clock")
                    } else if let remaining = sample.recordedRemaining, remaining < 20 {
                        sampleBadge("额度紧张", icon: "exclamationmark.triangle.fill")
                    } else if sample.recordedRemaining == nil {
                        sampleBadge("待更新", icon: "hourglass")
                    }
                }
                Text(sample.recordedRemaining.map { "\($0)%" } ?? "—")
                    .font(.system(size: numberSize, weight: .medium)).monospacedDigit()
                if let remaining = sample.recordedRemaining {
                    ProgressView(value: Double(remaining), total: 100)
                        .tint(DashboardPalette.progress)
                    if sample.isStale && !compactMetadata {
                        Text("等待新采样").font(.caption2).foregroundStyle(secondaryInk)
                    }
                }
                Text(sampleDescription(sample, at: context.date))
                    .font(.caption2).foregroundStyle(secondaryInk)
                    .help(sample.description)
                if showsResetTime, let window, window.resetsAt > context.date,
                   sample.recordedRemaining != nil {
                    let resetTime = window.resetsAt.formatted(.dateTime.month().day().hour().minute())
                    let weekday = window.resetsAt.formatted(.dateTime.weekday(.abbreviated).locale(Locale(identifier: "zh_CN")))
                    Text("重置于 \(resetTime) \(weekday)")
                        .font(.caption2).foregroundStyle(secondaryInk)
                        .help("额度采样记录的重置时间：\(window.resetsAt.formatted(date: .complete, time: .standard))")
                }
            }
        }
    }

    private func sampleBadge(_ title: String, icon: String) -> some View {
        Label(title, systemImage: icon)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(DashboardPalette.ink)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .overlay(Capsule().strokeBorder(DashboardPalette.divider, lineWidth: 1))
            .fixedSize()
    }

    private func sampleDescription(_ sample: QuotaSampleState, at now: Date) -> String {
        guard compactMetadata, sample.recordedRemaining != nil, let sampledAt else { return sample.description }
        let timestamp = Calendar.current.isDate(sampledAt, inSameDayAs: now)
            ? sampledAt.formatted(.dateTime.hour().minute())
            : sampledAt.formatted(.dateTime.month().day().hour().minute())
        return "采样于 \(timestamp) · 非实时"
    }
}

struct SkydiveQuotaView: View {
    let quota: SkydiveQuota
    var secondaryInk: Color = DashboardPalette.secondaryInk

    var body: some View {
        TimelineView(.explicit(([Date.now] + quota.deadlines).sorted())) { context in
            let now = context.date
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text("Skydive").fontWeight(.semibold)
                    switch quota.kind {
                    case .shared: Text("与 Codex 共享").foregroundStyle(secondaryInk)
                    case .independent: Text("独立额度").foregroundStyle(secondaryInk)
                    case .unspecifiedSeat: Text("席位类型未知").foregroundStyle(secondaryInk)
                    }
                }
                if quota.kind == .unspecifiedSeat {
                    Text("Premium 席位与 Codex 共享额度").foregroundStyle(secondaryInk)
                } else if quota.weekly == nil && quota.fiveHour == nil {
                    Text("账户未返回 Skydive 额度").foregroundStyle(secondaryInk)
                } else {
                    if let window = quota.fiveHour { row("5 小时", window, now: now) }
                    if let window = quota.weekly { row("7 天", window, now: now) }
                }
            }
            .font(.caption)
            .help(quota.kind == .shared ? "显示账户剩余额度，无法单独拆分 Skydive 消耗。" : "仅显示账户明确提供的 Skydive 额度。")
        }
    }

    private func row(_ title: String, _ window: RateWindow, now: Date) -> some View {
        let sample = QuotaSampleState(percent: window.usedPercent, sampledAt: quota.sampledAt,
                                      resetsAt: window.resetsAt, now: now)
        return HStack(spacing: 6) {
            Text(title).foregroundStyle(secondaryInk)
            if let remaining = sample.recordedRemaining {
                Text(sample.isStale ? "上次剩余 \(remaining)%" : "剩余 \(remaining)%").fontWeight(.medium)
                Spacer(minLength: 0)
                Text("\(window.resetsAt, format: .dateTime.month().day().hour().minute()) 重置")
                    .foregroundStyle(secondaryInk)
            } else {
                Text("待更新").foregroundStyle(secondaryInk)
            }
        }
        .monospacedDigit()
        .help(sample.description)
    }
}

struct RateLimitView: View {
    let title: String
    let window: RateWindow
    var sampledAt: Date? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            QuotaSampleView(title: title, window: window, sampledAt: sampledAt, numberSize: 20)
            Text("约 \(UsageFormatters.countdown(to: window.resetsAt)) 后重置")
                .font(.caption).foregroundStyle(DashboardPalette.secondaryInk)
        }
    }
}
