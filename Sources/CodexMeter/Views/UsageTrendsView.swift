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
            DashboardPanel {
                HStack(spacing: 24) {
                    TrendMetric(title: "今日 Token", value: UsageFormatters.tokens(store.snapshot.today.total))
                    Divider().frame(height: 38)
                    TrendMetric(title: "近 7 天 Token", value: UsageFormatters.tokens(store.snapshot.lastSevenDays.total))
                    Divider().frame(height: 38)
                    TrendMetric(title: "本月 Token", value: UsageFormatters.tokens(store.snapshot.thisMonth.total))
                }
            }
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
            DashboardPanel {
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
                        .frame(height: 220)
                    if viewState.trendGranularity == .hourly {
                        Text("连续 24 个小时，含当前未结束的小时。— 表示未记录 Token 增量，不能据此判断消耗为 0。")
                            .font(.caption).foregroundStyle(DashboardPalette.secondaryInk)
                    }
                }
            }
        }
        .padding(28).frame(maxWidth: 1_100, alignment: .leading)
    }
}

struct TrendBars: View {
    let samples: [TrendPoint]
    let hourly: Bool
    let maximum: Int
    @Binding var selectedPoint: TrendPoint?

    var body: some View {
        GeometryReader { proxy in
            let slotWidth = proxy.size.width / CGFloat(max(1, samples.count))
            let labelStep = max(1, Int(ceil(52 / max(1, slotWidth))))
            HStack(alignment: .bottom, spacing: 0) {
                ForEach(Array(samples.enumerated()), id: \.element.id) { index, point in
                    let showsLabels = index.isMultiple(of: labelStep)
                    let labelWidth = min(slotWidth * CGFloat(labelStep), 90)
                    let detail = point.formattedDetail
                    let day = point.date.formatted(.dateTime.month(.defaultDigits).day())
                    let label = hourly ? point.date.formatted(.dateTime.hour()) : day
                    VStack(spacing: 7) {
                        Spacer(minLength: 0)
                        Text(showsLabels ? (point.tokens.map(UsageFormatters.tokens) ?? "—") : " ")
                            .font(.caption2).foregroundStyle(DashboardPalette.secondaryInk)
                            .lineLimit(1).minimumScaleFactor(0.76)
                            .frame(width: labelWidth)
                        RoundedRectangle(cornerRadius: 5)
                            .fill(point.tokens == nil ? DashboardPalette.divider : DashboardPalette.chart.opacity(selectedPoint == point || point.tokens == maximum ? 1 : 0.54))
                            .frame(width: min(48, slotWidth * 0.52),
                                   height: point.tokens.map { max(3, proxy.size.height * 0.65 * CGFloat($0) / CGFloat(maximum)) } ?? 1)
                        Text(showsLabels ? label : " ")
                            .font(.caption2).foregroundStyle(DashboardPalette.secondaryInk).lineLimit(1)
                            .minimumScaleFactor(0.76).frame(width: max(1, labelWidth - 5))
                    }
                    .frame(width: slotWidth, height: proxy.size.height, alignment: .bottom)
                    .background(selectedPoint == point ? DashboardPalette.selection : Color.clear,
                                in: RoundedRectangle(cornerRadius: 5))
                    .contentShape(Rectangle())
                    .onHover { isOver in
                        if isOver { selectedPoint = point }
                        else if selectedPoint == point { selectedPoint = nil }
                    }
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
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.callout).foregroundStyle(DashboardPalette.secondaryInk)
            Text(value).font(.system(size: 26, weight: .semibold, design: .rounded)).monospacedDigit()
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}
