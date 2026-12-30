import SwiftUI

struct DesktopWidgetView: View {
    let store: UsageStore
    let dismiss: () -> Void
    @AppStorage(AppAppearance.preferenceKey) private var appearance = AppAppearance.system.rawValue

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        content
            .background(DashboardPalette.canvas, in: shape)
            .overlay(shape.strokeBorder(DashboardPalette.divider))
            .preferredColorScheme((AppAppearance(rawValue: appearance) ?? .system).colorScheme)
    }

    @ViewBuilder private var content: some View {
        if store.usesGrok {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("Grok Build").font(.headline)
                    Spacer()
                    Button(action: dismiss) { Image(systemName: "xmark").frame(width: 24, height: 24) }
                        .buttonStyle(.plain).accessibilityLabel("隐藏桌面悬浮窗")
                }
                ScrollView { GrokBuildView(store: store) }.scrollBounceBehavior(.basedOnSize)
            }.padding(16).frame(width: 300, height: 320, alignment: .topLeading)
                .foregroundStyle(DashboardPalette.ink)
                .tint(DashboardPalette.accent)
        } else {
            TimelineView(.explicit([Date.now] + store.snapshot.quotaDisplayDeadlines)) { _ in
                codexWidget
            }
        }
    }

    private var codexWidget: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Label("Codex Health", systemImage: "waveform.path.ecg").foregroundStyle(DashboardPalette.accent)
                    .font(.headline)
                Spacer()
                Button(action: dismiss) {
                    Image(systemName: "xmark")
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
                .foregroundStyle(DashboardPalette.secondaryInk)
                .accessibilityLabel("隐藏桌面悬浮窗").help("隐藏桌面悬浮窗")
            }

            MenuQuotaSummary(snapshot: store.snapshot, velocity: store.measuredVelocity?.percentPerHour,
                             showsOtherQuotas: false)
                .padding(10)
                .background(DashboardPalette.surface.opacity(0.72), in: RoundedRectangle(cornerRadius: 12))

            HStack(spacing: 8) {
                Metric(title: "今天", value: UsageFormatters.tokens(store.snapshot.today.total))
                Metric(title: "近 7 天", value: UsageFormatters.tokens(store.snapshot.lastSevenDays.total))
                Metric(title: "本月", value: UsageFormatters.tokens(store.snapshot.thisMonth.total))
            }

            FlatDivider()
            if store.snapshot.contextWindow > 0 {
                HStack {
                    Text("当前上下文")
                    Spacer()
                    Text("\(UsageFormatters.tokens(store.snapshot.currentContextUsed)) / \(UsageFormatters.tokens(store.snapshot.contextWindow))")
                        .monospacedDigit()
                }
                .font(.caption)
                .foregroundStyle(DashboardPalette.secondaryInk)
                ProgressView(value: min(1, max(0, Double(store.snapshot.currentContextUsed) / Double(store.snapshot.contextWindow))))
                    .accessibilityLabel("当前上下文占比")
            }

            Spacer(minLength: 0)
            HStack {
                UsageRefreshStatusView(store: store, compact: true)
                Spacer()
                Button {
                    Task { await store.refresh(userInitiated: true) }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(store.isRefreshing)
                .help("刷新本机用量")
                .accessibilityLabel("刷新本机用量")
            }
            .font(.caption)
            .foregroundStyle(DashboardPalette.secondaryInk)
        }
        .padding(16)
        .frame(width: 300, height: 320, alignment: .topLeading)
        .foregroundStyle(DashboardPalette.ink)
        .tint(DashboardPalette.accent)
        .progressViewStyle(FlatProgressStyle())
    }

}

private struct Metric: View {
    let title: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(DashboardPalette.secondaryInk)
            Text(value)
                .font(.system(size: 17, weight: .semibold, design: .rounded))
                .monospacedDigit().lineLimit(1).minimumScaleFactor(0.72)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 3)
    }
}
