import SwiftUI

@MainActor
struct UsageTrendsView: View {
    let store: UsageStore
    @Bindable var viewState: DashboardViewState
    @AppStorage(TrendChartStyle.preferenceKey) private var chartStyle = TrendChartStyle.bars.rawValue

    init(store: UsageStore, viewState: DashboardViewState? = nil) {
        self.store = store
        self.viewState = viewState ?? DashboardViewState()
    }

    private var points: [TrendPoint] {
        switch viewState.trendGranularity {
        case .daily:
            return store.snapshot.dailyUsage.map { TrendPoint(date: $0.date, tokens: $0.tokens) }
        case .hourly:
            return TrendSeries.hourly(records: store.snapshot.recentRecords)
        }
    }

    var body: some View {
        let points = self.points
        let recorded = points.compactMap(\.tokens)
        let total = recorded.reduce(0, +)
        let peak = recorded.max()
        VStack(alignment: .leading, spacing: 20) {
            PageHeader(title: "使用趋势", subtitle: "按 Token 计数增量归属实际发生的日期和小时。", store: store)
            HStack {
                Picker("粒度", selection: $viewState.trendGranularity) {
                    ForEach(TrendGranularity.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden().frame(width: 200)
                TrendChartPicker(selection: $chartStyle)
                Spacer()
                Text("已记录总计 \(UsageFormatters.tokens(total)) Token")
                    .foregroundStyle(DashboardPalette.secondaryInk)
            }
            DashboardCard {
                VStack(alignment: .leading, spacing: 18) {
                    HStack {
                        Text(viewState.trendGranularity == .daily ? "近 7 天 Token 趋势" : "近 24 小时 Token 趋势")
                            .font(.headline)
                        Spacer()
                        if let peak {
                            Text("峰值 \(UsageFormatters.tokens(peak))")
                                .font(.caption).foregroundStyle(DashboardPalette.secondaryInk)
                        }
                    }
                    UsageTrendChart(samples: points, hourly: viewState.trendGranularity == .hourly,
                                    style: TrendChartStyle(rawValue: chartStyle) ?? .bars)
                        .frame(height: 250)
                    if viewState.trendGranularity == .hourly {
                        Text("连续 24 个小时，含当前未结束的小时。— 表示未记录 Token 增量，不能据此判断消耗为 0。")
                            .font(.caption).foregroundStyle(DashboardPalette.secondaryInk)
                    }
                }
            }
            HStack(spacing: 16) {
                TrendMetric(title: "今天", value: UsageFormatters.tokens(store.snapshot.today.total))
                TrendMetric(title: "近 7 天", value: UsageFormatters.tokens(store.snapshot.lastSevenDays.total))
                TrendMetric(title: "本月", value: UsageFormatters.tokens(store.snapshot.thisMonth.total))
            }
        }
        .padding(28).frame(maxWidth: 1_100, alignment: .leading)
    }
}

struct TrendBars: View {
    let samples: [TrendPoint]
    let hourly: Bool
    let maximum: Int

    var body: some View {
        GeometryReader { proxy in
            let slotWidth = proxy.size.width / CGFloat(max(1, samples.count))
            let labelStep = max(1, Int(ceil(42 / max(1, slotWidth))))
            HStack(alignment: .bottom, spacing: max(2, slotWidth * 0.16)) {
                ForEach(Array(samples.enumerated()), id: \.element.id) { index, point in
                    let showsLabels = index.isMultiple(of: labelStep)
                    let detail = point.formattedDetail
                    VStack(spacing: 7) {
                        Spacer(minLength: 0)
                        Text(showsLabels ? (point.tokens.map(UsageFormatters.tokens) ?? "—") : " ")
                            .font(.caption2).foregroundStyle(DashboardPalette.secondaryInk)
                            .lineLimit(1)
                        RoundedRectangle(cornerRadius: 2)
                            .fill(point.tokens == nil ? DashboardPalette.divider : DashboardPalette.chart)
                            .frame(width: min(32, slotWidth * 0.5),
                                   height: point.tokens.map { max(3, proxy.size.height * 0.65 * CGFloat($0) / CGFloat(maximum)) } ?? 1)
                        Text(showsLabels ? point.date.formatted(hourly ? .dateTime.hour() : .dateTime.month().day()) : " ")
                            .font(.caption2).foregroundStyle(DashboardPalette.secondaryInk).lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    .help(detail)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(detail)
                }
            }
        }
    }

}

private struct TrendMetric: View {
    let title: String; let value: String
    var body: some View {
        DashboardCard {
            VStack(alignment: .leading, spacing: 7) {
                Text(title).font(.caption).foregroundStyle(DashboardPalette.secondaryInk)
                Text(value).font(.title2.weight(.medium)).foregroundStyle(DashboardPalette.ink).monospacedDigit()
                Text("Token 消耗").font(.caption2).foregroundStyle(DashboardPalette.secondaryInk)
            }
        }.frame(maxWidth: .infinity)
    }
}
