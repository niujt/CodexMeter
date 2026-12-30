import SwiftUI
import Charts

enum TrendChartStyle: String, CaseIterable, Identifiable {
    case bars, line, area, points
    static let preferenceKey = "codexMeter.trendChartStyle"
    var id: String { rawValue }
    var title: String {
        switch self {
        case .bars: "柱状图"
        case .line: "折线图"
        case .area: "面积图"
        case .points: "散点图"
        }
    }
    var symbol: String {
        switch self {
        case .bars: "chart.bar.fill"
        case .line: "chart.xyaxis.line"
        case .area: "chart.line.uptrend.xyaxis"
        case .points: "chart.dots.scatter"
        }
    }
}

struct TrendChartPicker: View {
    @Binding var selection: String
    var body: some View {
        Picker("图表类型", selection: $selection) {
            ForEach(TrendChartStyle.allCases) { style in
                Label(style.title, systemImage: style.symbol).tag(style.rawValue)
            }
        }
        .pickerStyle(.menu)
        .labelsHidden()
        .frame(width: 120)
        .accessibilityLabel("图表类型")
        .help("选择趋势图，默认为柱状图")
    }
}

struct UsageTrendChart: View {
    let samples: [TrendPoint]
    let hourly: Bool
    let style: TrendChartStyle

    @State private var selectedPoint: TrendPoint?
    @FocusState private var focused: Bool

    var body: some View {
        if let maximum = samples.lazy.compactMap(\.tokens).max() {
            Group {
                if style == .bars {
                    TrendBars(samples: samples, hourly: hourly, maximum: max(1, maximum), selectedPoint: $selectedPoint)
                } else {
                    ContinuousTrendChart(
                        samples: samples, segments: TrendSeries.contiguousSegments(samples),
                        maximum: max(1, maximum), hourly: hourly, style: style, hovered: $selectedPoint
                    )
                }
            }
            .focusable()
            .focused($focused)
            .onKeyPress(.leftArrow) { move(-1) }
            .onKeyPress(.rightArrow) { move(1) }
            .onKeyPress(.escape) {
                guard selectedPoint != nil else { return .ignored }
                selectedPoint = nil
                return .handled
            }
            .onChange(of: focused) { _, value in if !value { selectedPoint = nil } }
            .onChange(of: style) { _, _ in selectedPoint = nil }
            .onChange(of: samples) { _, _ in selectedPoint = nil }
            .accessibilityHint("使用左右方向键查看每个时段的用量")
            .safeAreaInset(edge: .bottom, spacing: 6) {
                HStack(spacing: 5) {
                    Image(systemName: selectedPoint == nil ? "cursorarrow" : "scope")
                        .accessibilityHidden(true)
                    Text(selectedPoint?.formattedDetail ?? "悬停或按左右键查看用量")
                        .monospacedDigit().lineLimit(1).minimumScaleFactor(0.85)
                    Spacer(minLength: 0)
                }
                .font(.caption)
                .foregroundStyle(selectedPoint == nil ? DashboardPalette.secondaryInk : DashboardPalette.accent)
                .frame(height: 17)
            }
        } else {
            ContentUnavailableView("暂无已记录用量", systemImage: "chart.bar.xaxis")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func move(_ offset: Int) -> KeyPress.Result {
        guard !samples.isEmpty else { return .ignored }
        if let selectedPoint, let index = samples.firstIndex(of: selectedPoint) {
            self.selectedPoint = samples[max(0, min(samples.count - 1, index + offset))]
        } else {
            selectedPoint = offset < 0 ? samples.last : samples.first
        }
        return .handled
    }
}

private struct ContinuousTrendChart: View {
    let samples: [TrendPoint]
    let segments: [[TrendPoint]]
    let maximum: Int
    let hourly: Bool
    let style: TrendChartStyle
    @Binding var hovered: TrendPoint?

    private var domain: ClosedRange<Date> {
        let first = samples.first?.date ?? .now
        let last = samples.last?.date ?? first
        return first...(last > first ? last : first.addingTimeInterval(hourly ? 3_600 : 86_400))
    }

    var body: some View {
        Chart {
            ForEach(segments.indices, id: \.self) { segmentID in
                ForEach(segments[segmentID]) { point in
                    if style == .area {
                        AreaMark(x: .value("时间", point.date), y: .value("Token", point.tokens ?? 0),
                                 series: .value("连续记录", segmentID))
                            .foregroundStyle(DashboardPalette.chart.opacity(0.18))
                            .interpolationMethod(.linear)
                            .accessibilityHidden(true)
                    }
                    if style != .points {
                        LineMark(x: .value("时间", point.date), y: .value("Token", point.tokens ?? 0),
                                 series: .value("连续记录", segmentID))
                            .foregroundStyle(DashboardPalette.chart)
                            .lineStyle(StrokeStyle(lineWidth: 2))
                            .interpolationMethod(.linear)
                            .accessibilityHidden(true)
                    }
                    PointMark(x: .value("时间", point.date), y: .value("Token", point.tokens ?? 0))
                        .foregroundStyle(DashboardPalette.chart)
                        .symbolSize(style == .points ? 35 : 18)
                }
            }
            if let hovered {
                RuleMark(x: .value("所选时间", hovered.date))
                    .foregroundStyle(DashboardPalette.secondaryInk.opacity(0.5))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                    .accessibilityHidden(true)
            }
        }
        .chartXScale(domain: domain)
        .chartYScale(domain: 0...maximum)
        .chartLegend(.hidden)
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: hourly ? 6 : 7)) { _ in
                AxisGridLine().foregroundStyle(DashboardPalette.divider)
                AxisValueLabel(format: hourly ? Date.FormatStyle.dateTime.hour() : Date.FormatStyle.dateTime.month().day())
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading) { value in
                AxisGridLine().foregroundStyle(DashboardPalette.divider)
                AxisValueLabel {
                    if let tokens = value.as(Int.self) {
                        Text(UsageFormatters.tokens(tokens))
                    }
                }
            }
        }
        .chartOverlay { proxy in
            GeometryReader { geometry in
                Rectangle().fill(.clear).contentShape(Rectangle())
                    .onContinuousHover { phase in
                        switch phase {
                        case .active(let location):
                            guard let plotFrame = proxy.plotFrame else {
                                hovered = nil
                                return
                            }
                            let frame = geometry[plotFrame]
                            guard frame.contains(location),
                                  let date: Date = proxy.value(atX: location.x - frame.minX) else {
                                hovered = nil
                                return
                            }
                            let point = samples.min { abs($0.date.timeIntervalSince(date)) < abs($1.date.timeIntervalSince(date)) }
                            if hovered != point { hovered = point }
                        case .ended:
                            hovered = nil
                        }
                    }
            }
        }
        .accessibilityLabel(style.title)
        .accessibilityValue("已记录 \(segments.reduce(0) { $0 + $1.count }) 个时间段，缺少记录的时间段保留空白")
    }
}

extension TrendPoint {
    var formattedDetail: String {
        let zone = TimeZone.current.abbreviation(for: date)
        let time = date.formatted(date: .abbreviated, time: .shortened)
        let value = tokens.map { "\($0.formatted()) Token" } ?? "未记录 Token 增量"
        return [time, zone, "·", value].compactMap { $0 }.joined(separator: " ")
    }
}

