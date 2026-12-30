import SwiftUI

struct DashboardTitle: View {
    let title: String
    let subtitle: String

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.system(size: 25, weight: .bold)).accessibilityAddTraits(.isHeader)
            Text(subtitle).font(.callout).foregroundStyle(DashboardPalette.secondaryInk)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct StatusTip: View {
    let text: String
    let icon: String
    let color: Color

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: icon).foregroundStyle(color).accessibilityHidden(true)
            Text(text).foregroundStyle(DashboardPalette.ink)
        }
        .font(.caption.weight(.semibold))
        .padding(.horizontal, 9).padding(.vertical, 5)
        .background(color.opacity(0.1), in: Capsule())
        .fixedSize()
    }
}

struct PageHeader: View {
    let title: String
    let subtitle: String
    let store: UsageStore

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            DashboardTitle(title: title, subtitle: subtitle)
            if let error = store.errorMessage {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout).foregroundStyle(DashboardPalette.quotaColor(.red))
                    .textSelection(.enabled)
            }
        }
    }
}

/// A stable status row: checking local files never implies a new quota observation.
struct UsageRefreshStatusView: View {
    let store: UsageStore
    var compact = false
    var secondaryInk: Color = DashboardPalette.secondaryInk

    private var feedback: UsageRefreshFeedback? {
        guard let feedback = store.refreshFeedback,
              (store.lastSuccessfulRefresh ?? .distantPast) <= feedback.checkedAt else { return nil }
        return feedback
    }

    private var message: String {
        if store.isRefreshing {
            return store.isWaitingForQuota ? "正在查询账户额度…" : "正在刷新本机用量…"
        }
        if store.errorMessage != nil {
            return feedback?.outcome == .failed ? "刷新失败，请查看提示" : "读取不完整，请查看提示"
        }
        if let feedback { return feedback.message }
        return store.lastSuccessfulRefresh == nil ? "等待本机记录" : "本机统计已更新"
    }

    private var symbol: String {
        if store.errorMessage != nil { return "exclamationmark.triangle" }
        switch feedback?.outcome {
        case .incomplete, .failed: return "exclamationmark.triangle"
        case .noNewSample: return "clock"
        case .newSample: return "checkmark.circle"
        case nil: return "clock.arrow.circlepath"
        }
    }

    private var detail: String {
        if store.isRefreshing { return store.loadingMessage }
        var lines = [message]
        if let checkedAt = feedback?.checkedAt ?? store.lastSuccessfulRefresh {
            lines.append("检查完成于 \(checkedAt.formatted(date: .abbreviated, time: .standard))")
        }
        if let error = store.errorMessage ?? feedback?.detail { lines.append(error) }
        lines.append("检查时间表示本轮刷新完成；额度以实际采样时间为准。")
        return lines.joined(separator: "\n")
    }

    var body: some View {
        HStack(spacing: 6) {
            if store.isRefreshing {
                ProgressView().progressViewStyle(.circular).controlSize(.mini)
                    .frame(width: 14, height: 14)
            } else {
                Image(systemName: symbol).frame(width: 14)
            }
            Text(message).lineLimit(1).truncationMode(.tail)
            if !compact, !store.isRefreshing,
               let checkedAt = feedback?.checkedAt ?? store.lastSuccessfulRefresh {
                Text("·")
                Text(checkedAt.formatted(.dateTime.hour().minute()))
                    .monospacedDigit()
            }
        }
        .font(compact ? .caption2 : .caption)
        .foregroundStyle(secondaryInk)
        .frame(height: compact ? 18 : 24)
        .help(detail)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(detail)
    }
}

struct QuotaHealthBadge: View {
    let health: QuotaHealth

    var body: some View {
        StatusTip(text: health.title, icon: health.icon, color: health.color)
            .help(health.detail)
            .accessibilityLabel("\(health.title)。\(health.detail)")
    }
}

struct TokenUsageBreakdownView: View {
    let usage: TokenUsage
    var title = "今日 Token 构成"
    var selectedRange: Binding<String>? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(title).font(.callout.weight(.semibold))
                if let selectedRange {
                    Picker("Token 统计范围", selection: selectedRange) {
                        Text("今天").tag("today")
                        Text("近 7 天").tag("week")
                        Text("本月").tag("month")
                    }
                    .pickerStyle(.segmented).labelsHidden().frame(width: 200)
                }
                Spacer()
                Text("合计 \(UsageFormatters.tokens(usage.total))")
                    .font(.caption).monospacedDigit().foregroundStyle(DashboardPalette.secondaryInk)
            }
            let values = [usage.uncachedInput, usage.cachedInputPortion, max(0, usage.output)]
            let names = ["非缓存输入", "缓存输入", "输出"]
            let shades = [DashboardPalette.ink, DashboardPalette.ink.opacity(0.52), DashboardPalette.ink.opacity(0.22)]
            let total = values.reduce(0.0) { $0 + Double($1) }
            if total > 0 {
                GeometryReader { bounds in
                    HStack(spacing: 0) {
                        ForEach(values.indices, id: \.self) { i in
                            Rectangle().fill(shades[i])
                                .frame(width: bounds.size.width * Double(values[i]) / total)
                        }
                    }
                    .clipShape(Capsule())
                }
                .frame(height: 8)
                .accessibilityHidden(true)
            }
            HStack(alignment: .top, spacing: 20) {
                ForEach(values.indices, id: \.self) { i in
                    HStack(alignment: .top, spacing: 7) {
                        Circle().fill(shades[i]).frame(width: 8, height: 8).padding(.top, 3)
                        MetricRow(names[i], UsageFormatters.tokens(values[i]))
                    }
                }
            }
            Text("缓存输入已计入合计。订阅额度以账户采样为准。")
                .font(.caption).foregroundStyle(DashboardPalette.secondaryInk)
                .fixedSize(horizontal: false, vertical: true)
                .help("非缓存输入 = 输入 − 缓存输入。缓存通常使用较低费率，并非免费；推理 Token 已包含在输出中。")
        }
    }
}

struct DashboardSidebar: View {
    @Binding var selection: String?
    var showsTitles = false
    var toggleTitles: (() -> Void)?
    static let railWidth: CGFloat = 72
    static let expandedWidth: CGFloat = 168
    // Preserve the same 908 pt of usable content as the minimum 980 pt window.
    static func canExpand(in width: CGFloat) -> Bool { width >= 980 - railWidth + expandedWidth }
    static let items: [(String, String)] = [
        ("健康报告", "house"),
        ("任务监控", "list.bullet.rectangle"),
        ("使用趋势", "chart.xyaxis.line"),
        ("模型与效率", "cpu"),
        ("项目与用量", "folder"),
        ("预测与风险", "scope"),
        ("历史记录", "clock"),
        ("API 用量与费用", "creditcard"),
        ("DeepSeek 余额", "yensign.circle")
    ]

    var body: some View {
        VStack(spacing: 5) {
            ForEach(Array(Self.items.enumerated()), id: \.element.0) { index, item in
                if showsTitles && (index == 0 || index == 2 || index == 7) {
                    Text(index == 0 ? "概览" : index == 2 ? "用量分析" : "账户")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(DashboardPalette.secondaryInk)
                        .frame(width: 124, alignment: .leading)
                        .padding(.top, index == 0 ? 0 : 12)
                        .accessibilityAddTraits(.isHeader)
                } else if index == 2 || index == 7 {
                    FlatDivider().frame(width: showsTitles ? 134 : 26).padding(.vertical, 7)
                }
                let selected = selection == item.0
                Button { selection = item.0 } label: {
                    HStack(spacing: 10) {
                        Image(systemName: item.1)
                            .font(.system(size: 16, weight: selected ? .semibold : .medium))
                            .frame(width: 21)
                        if showsTitles {
                            Text(item.0).font(.system(size: 13, weight: selected ? .semibold : .medium))
                                .lineLimit(1)
                        }
                    }
                    .padding(.horizontal, showsTitles ? 10 : 0)
                    .foregroundStyle(selected ? DashboardPalette.accent : DashboardPalette.ink)
                    .frame(width: showsTitles ? 146 : 42, height: 40, alignment: showsTitles ? .leading : .center)
                    .contentShape(Rectangle())
                }
                .buttonStyle(DashboardNavigationButtonStyle(selected: selected))
                .keyboardShortcut(KeyEquivalent(Character(String(index + 1))), modifiers: .command)
                .help("\(item.0) · ⌘\(index + 1)")
                .accessibilityLabel(item.0)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
            if let toggleTitles {
                Spacer(minLength: 12)
                Button(action: toggleTitles) {
                    HStack(spacing: 10) {
                        Image(systemName: "sidebar.left").frame(width: 21)
                        if showsTitles { Text("收起侧栏").font(.callout) }
                    }
                    .padding(.horizontal, showsTitles ? 10 : 0)
                    .frame(width: showsTitles ? 146 : 42, height: 34, alignment: showsTitles ? .leading : .center)
                    .contentShape(Rectangle())
                }
                .foregroundStyle(DashboardPalette.secondaryInk)
                .buttonStyle(DashboardNavigationButtonStyle(selected: false))
                .accessibilityLabel(showsTitles ? "收起侧栏" : "展开侧栏")
                .help(showsTitles ? "只显示导航图标" : "显示页面名称")
            }
        }
        .frame(width: showsTitles ? Self.expandedWidth : Self.railWidth)
        .padding(.vertical, 22)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(DashboardPalette.surface)
        .overlay(alignment: .trailing) { Rectangle().fill(DashboardPalette.divider).frame(width: 1) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("用量导航")
    }
}

struct DashboardNavigationButtonStyle: ButtonStyle {
    let selected: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 12)
        let highlighted = hovered || configuration.isPressed
        return configuration.label
            .background {
                shape.fill(selected ? DashboardPalette.selection : highlighted ? DashboardPalette.hover : .clear)
            }
            .overlay(alignment: .leading) {
                if selected {
                    Capsule().fill(DashboardPalette.ink).frame(width: 3, height: 16)
                }
            }
            .overlay {
                if selected && contrast == .increased {
                    shape.strokeBorder(DashboardPalette.ink, lineWidth: 1)
                }
            }
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.985 : 1)
            .onHover { hovered = $0 }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: hovered)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// Row buttons keep their full hit area and a visible pointer affordance.
struct DashboardRowStyle: ButtonStyle {
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(Rectangle())
            .background {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(configuration.isPressed ? DashboardPalette.selection : hovered ? DashboardPalette.hover : .clear)
                    .padding(.horizontal, -6)
            }
            .onHover { hovered = $0 }
    }
}

struct DashboardPanel<Content: View>: View {
    let content: Content
    init(@ViewBuilder content: () -> Content) { self.content = content() }

    var body: some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20).padding(.vertical, 17)
            .dashboardSurface()
    }
}

extension View {
    func dashboardSurface() -> some View { modifier(DashboardSurface()) }
}

private struct DashboardSurface: ViewModifier {
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        content
            .background(DashboardPalette.surface, in: shape)
            .overlay(shape.strokeBorder(contrast == .increased ? DashboardPalette.secondaryInk : DashboardPalette.divider, lineWidth: 1))
    }
}

/// Glass is reserved for peripheral controls and floating surfaces.
struct PeripheralGlass: ViewModifier {
    var cornerRadius: CGFloat = 12
    var interactive = false
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @ViewBuilder func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        if reduceTransparency {
            content.background(Color(nsColor: .windowBackgroundColor), in: shape)
        } else if #available(macOS 26.0, *) {
            content.glassEffect(interactive ? .regular.interactive() : .regular, in: shape)
        } else {
            content.background(.regularMaterial, in: shape)
        }
    }
}

struct SummaryMetric: View {
    let title: String
    let value: String
    let detail: String
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.caption).foregroundStyle(DashboardPalette.secondaryInk)
            Text(value).font(.system(size: 26, weight: .semibold, design: .rounded)).monospacedDigit()
                .lineLimit(1).minimumScaleFactor(0.75).help(value)
            Text(detail).font(.caption).foregroundStyle(DashboardPalette.secondaryInk)
                .lineLimit(1).minimumScaleFactor(0.8).help(detail)
        }
    }
}

struct MetricRow: View {
    let title: String
    let value: String
    init(_ title: String, _ value: String) { self.title = title; self.value = value }
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.caption).foregroundStyle(DashboardPalette.secondaryInk)
            Text(value).font(.system(size: 15, weight: .semibold, design: .rounded)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.8)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension QuotaHealth {
    var color: Color {
        switch self {
        case .waiting, .insufficient: DashboardPalette.secondaryInk
        case .critical: DashboardPalette.quotaColor(.red)
        case .watch: DashboardPalette.quotaColor(.yellow)
        case .healthy: DashboardPalette.quotaColor(.green)
        }
    }
    var icon: String {
        switch self {
        case .waiting, .insufficient: "hourglass"
        case .critical: "exclamationmark.triangle.fill"
        case .watch: "exclamationmark.shield"
        case .healthy: "checkmark.shield.fill"
        }
    }
}

/// Draws determinate progress with the native value semantics intact.
struct FlatProgressStyle: ProgressViewStyle {
    func makeBody(configuration: Configuration) -> some View {
        if let fraction = configuration.fractionCompleted {
            VStack(alignment: .leading, spacing: 6) {
                configuration.label
                GeometryReader { proxy in
                    ZStack(alignment: .leading) {
                        Rectangle().fill(DashboardPalette.divider)
                        Rectangle().fill(DashboardPalette.progress)
                            .frame(width: proxy.size.width * min(1, max(0, fraction)))
                    }
                }
                .frame(height: 4).clipShape(Capsule())
                configuration.currentValueLabel
            }
        } else {
            VStack(spacing: 6) {
                configuration.label
                ProgressView().progressViewStyle(.circular)
                configuration.currentValueLabel
            }
        }
    }
}


struct FlatDivider: View {
    var body: some View {
        Rectangle().fill(DashboardPalette.divider).frame(height: 1)
    }
}
