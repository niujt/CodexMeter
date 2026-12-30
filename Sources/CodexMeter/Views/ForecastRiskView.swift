import SwiftUI

struct ForecastRiskView: View {
    let store: UsageStore
    @AppStorage(ForecastDurationUnit.preferenceKey) private var durationUnit = ForecastDurationUnit.hours.rawValue
    private var rate: RateWindow? { store.snapshot.currentSevenDayRate() }
    private var hourlyRate: Double? {
        QuotaHealth.velocity(rate: rate, measured: store.measuredVelocity?.percentPerHour)
    }
    private var runway: QuotaRunway { store.snapshot.quotaRunway(measuredVelocity: store.measuredVelocity?.percentPerHour) }
    private var health: QuotaHealth { .evaluate(rate: rate, percentPerHour: hourlyRate) }

    var body: some View {
        TimelineView(.explicit([Date.now] + store.snapshot.quotaDisplayDeadlines)) { _ in content }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 20) {
            PageHeader(title: "预测与风险", subtitle: "按近 1、6、24 小时的额度变化加权。样本不足时使用本周期平均速度。", store: store)
            if let rate {
                HStack(spacing: 14) {
                    QuotaHealthBadge(health: health)
                    Text(health.detail).font(.callout).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .padding(12)
                .dashboardSurface()
                HStack(alignment: .top, spacing: 16) {
                    DashboardPanel {
                        VStack(alignment: .leading, spacing: 12) {
                            QuotaSampleView(title: "7 天额度", window: rate, sampledAt: store.snapshot.mainRateSampledAt, numberSize: 36, showsResetTime: true, compactMetadata: true)
                            Text("约 \(UsageFormatters.countdown(to: rate.resetsAt)) 后重置").font(.caption).foregroundStyle(DashboardPalette.secondaryInk)
                        }
                        .frame(maxHeight: .infinity, alignment: .topLeading)
                    }.frame(maxWidth: .infinity)
                    DashboardPanel {
                        VStack(alignment: .leading, spacing: 12) {
                            HStack {
                                Text("预计可用时长").font(.headline)
                                Spacer(minLength: 8)
                                Picker("时间单位", selection: $durationUnit) {
                                    ForEach(ForecastDurationUnit.allCases) { Text($0.title).tag($0.rawValue) }
                                }
                                .pickerStyle(.segmented).labelsHidden().frame(width: 110)
                            }
                            Text(runway.hours.map { UsageFormatters.duration(hours: $0, unit: ForecastDurationUnit(rawValue: durationUnit) ?? .hours) } ?? "—")
                                .font(.system(size: 32, weight: .semibold, design: .rounded)).monospacedDigit()
                            if let hours = runway.hours {
                                let other: ForecastDurationUnit = durationUnit == ForecastDurationUnit.days.rawValue ? .hours : .days
                                Text("约 " + UsageFormatters.duration(hours: hours, unit: other) + " · " + UsageFormatters.forecastDayHint)
                                    .font(.caption).foregroundStyle(DashboardPalette.secondaryInk)
                            }
                            if case let .estimated(hours, _) = runway {
                                let now = Date.now
                                let projection = RunwayProjection(hours: hours, now: now, reset: rate.resetsAt)
                                HStack(spacing: 5) {
                                    Image(systemName: projection.sufficient ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                        .foregroundStyle(DashboardPalette.quotaColor(projection.sufficient ? .green : .red))
                                    Text(projection.status(now: now, reset: rate.resetsAt))
                                }.font(.callout.weight(.semibold))
                            } else {
                                Text(runway.summary)
                            }
                            Text("当前平均消耗 \(hourlyRate.map { String(format: "%.2f%% / 小时", $0) } ?? "—")").font(.caption).foregroundStyle(DashboardPalette.secondaryInk)
                        }
                        .frame(maxHeight: .infinity, alignment: .topLeading)
                    }.frame(maxWidth: .infinity)
                }.fixedSize(horizontal: false, vertical: true)
                DashboardPanel {
                    VStack(alignment: .leading, spacing: 14) {
                        Text("重置与估算依据").font(.headline)
                        FlatDivider()
                        RiskLine(icon: "clock.arrow.circlepath", color: DashboardPalette.ink, title: "下次重置（本地时间）", detail: rate.resetsAt.formatted(.dateTime.year().month().day().hour().minute()))
                        RiskLine(icon: "chart.line.uptrend.xyaxis", color: DashboardPalette.secondaryInk, title: "估算依据", detail: store.measuredVelocity.map { "已使用近 \($0.description) 小时的额度变化样本。" } ?? "暂无连续变化样本，已使用本周期平均速度。")
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    QuotaSampleView(title: "7 天额度", window: store.snapshot.sevenDayRate, sampledAt: store.snapshot.mainRateSampledAt)
                    Text("等待新额度采样后恢复预测").foregroundStyle(DashboardPalette.secondaryInk)
                }
                    .frame(maxWidth: .infinity, minHeight: 420)
            }
        }
        .padding(28).frame(maxWidth: 1_100, alignment: .leading)
    }
}

private struct RiskLine: View {
    let icon: String; let color: Color; let title: String; let detail: String
    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon).foregroundStyle(color).frame(width: 20)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.callout.weight(.semibold))
                Text(detail).font(.caption).foregroundStyle(DashboardPalette.secondaryInk)
            }
        }
    }
}
