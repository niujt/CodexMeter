import SwiftUI

@MainActor
struct HistoryRecordsView: View {
    let store: UsageStore
    @Bindable var viewState: DashboardViewState

    init(store: UsageStore, viewState: DashboardViewState? = nil) {
        self.store = store
        self.viewState = viewState ?? DashboardViewState()
    }

    var body: some View {
        let calendar = Calendar.current
        let range = viewState.historyRange.dateRange(calendar: calendar)
        let history = HistoryRecordsPresentation(
            records: store.snapshot.recentRecords, range: range,
            model: viewState.historyModel, project: viewState.historyProject, calendar: calendar
        )
        VStack(alignment: .leading, spacing: 20) {
            HStack {
                PageHeader(title: "历史记录", subtitle: "按额度周期和小时统计本机 Token，不保存会话正文。", store: store)
                Spacer()
                Picker("范围", selection: $viewState.historyRange) {
                    ForEach(HistoryRange.allCases) { Text($0.title).tag($0) }
                }.pickerStyle(.segmented).labelsHidden().frame(width: 200)
            }
            DashboardPanel {
                QuotaCyclePanel(store: store, range: range, expanded: $viewState.showsAllHistoryCycles)
                    .id(store.context?.id)
            }
            DashboardPanel {
                ResetHistoryView(store: store)
            }
            DashboardPanel { filters(history) }
            if history.days.isEmpty {
                ContentUnavailableView {
                    Label("没有符合条件的本地记录", systemImage: "clock.badge.questionmark")
                } description: {
                    Text("当前可浏览最近 30 天内已写入 Token 计数的会话记录。")
                } actions: {
                    if viewState.historyModel != nil || viewState.historyProject != nil {
                        Button("清除筛选") {
                            viewState.historyModel = nil
                            viewState.historyProject = nil
                        }
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 380)
            } else {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(history.days) { day in
                        Section {
                            ForEach(day.rows) { row in
                                HistoryRecordRow(record: row)
                            }
                        } header: {
                            HStack {
                                Text(day.date.formatted(.dateTime.year().month().day().weekday())).font(.headline)
                                Spacer()
                                Text(UsageFormatters.tokens(day.total))
                                    .font(.caption).foregroundStyle(DashboardPalette.secondaryInk)
                            }
                            .padding(.horizontal, 14).padding(.vertical, 12)
                            .background(DashboardPalette.ink.opacity(0.035))
                            .accessibilityAddTraits(.isHeader)
                        }
                    }
                }
                .dashboardSurface().clipShape(RoundedRectangle(cornerRadius: 14))
            }
        }
        .padding(28).frame(maxWidth: 1_100, alignment: .leading)
        .onChange(of: viewState.historyRange) { viewState.showsAllHistoryCycles = false }
        .onAppear { viewState.synchronizeHistoryContext(store.context?.id) }
    }

    private func filters(_ history: HistoryRecordsPresentation) -> some View {
        HStack(spacing: 12) {
            Picker("模型", selection: $viewState.historyModel) {
                Text("全部模型").tag(nil as String?)
                ForEach(history.models, id: \.self) { model in
                    Text(model == "全部模型" ? "全部模型（名称）" : model).tag(Optional(model))
                }
            }.frame(maxWidth: 190)
            Picker("项目", selection: $viewState.historyProject) {
                Text("全部项目").tag(nil as String?)
                ForEach(history.projects) { project in
                    Text(project.title).truncationMode(.middle).tag(Optional(project.id))
                }
            }.frame(maxWidth: 190)
            Spacer(minLength: 0)
            Text("\(history.rowCount) 条 · \(UsageFormatters.tokens(history.total)) Token")
                .foregroundStyle(DashboardPalette.secondaryInk)
                .monospacedDigit()
                .fixedSize()
        }
    }
}

struct HistoryRecordsPresentation {
    struct ProjectOption: Identifiable {
        let id: String
        let title: String
    }

    struct Row: Identifiable {
        struct ID: Hashable {
            let date: Date
            let project: String
            let model: String
        }

        let id: ID
        let tokens: Int
    }

    struct Day: Identifiable {
        let date: Date
        let total: Int
        let rows: [Row]
        var id: Date { date }
    }

    let models: [String]
    let projects: [ProjectOption]
    let rowCount: Int
    let total: Int
    let days: [Day]

    init(records: [UsageRecord], range: ClosedRange<Date>, model: String?, project: String?, calendar: Calendar) {
        var modelNames: Set<String> = []
        var projectPaths: Set<String> = []
        var totalsByHour: [Row.ID: Int] = [:]
        var total = 0
        for record in records {
            modelNames.insert(record.model)
            projectPaths.insert(record.project)
            guard range.contains(record.date),
                  model == nil || record.model == model,
                  project == nil || record.project == project else { continue }
            let id = Row.ID(date: record.date, project: record.project, model: record.model)
            totalsByHour[id, default: 0] += record.tokens
            total += record.tokens
        }
        self.total = total
        rowCount = totalsByHour.count
        models = modelNames.sorted()

        let namedProjects = projectPaths.sorted().map { path in
            ProjectOption(id: path, title: path.isEmpty ? "未归属路径" : URL(fileURLWithPath: path).lastPathComponent)
        }
        let projectsByTitle = Dictionary(grouping: namedProjects, by: \.title)
        projects = namedProjects.map { option in
            guard !option.id.isEmpty, option.title == "全部项目" || projectsByTitle[option.title, default: []].count > 1 else {
                return option
            }
            return ProjectOption(id: option.id, title: option.id)
        }

        let rowsByDay = Dictionary(grouping: totalsByHour.map { Row(id: $0.key, tokens: $0.value) }) {
            calendar.startOfDay(for: $0.id.date)
        }
        days = rowsByDay.sorted { $0.key > $1.key }.map { date, rows in
            let sorted = rows.sorted { first, second in
                if first.id.date != second.id.date { return first.id.date > second.id.date }
                if first.id.project != second.id.project { return first.id.project < second.id.project }
                return first.id.model < second.id.model
            }
            return Day(date: date, total: rows.reduce(0) { $0 + $1.tokens }, rows: sorted)
        }
    }
}

private struct QuotaCyclePanel: View {
    let store: UsageStore
    let range: ClosedRange<Date>
    @Binding var expanded: Bool
    @State private var minutes = 10_080
    @State private var cycles: [QuotaCycle] = []
    @AppStorage("codexMeter.quotaCycles.excludeIdle") private var excludeIdle = true

    private struct Input: Equatable, Sendable {
        let points: [QuotaCyclePoint]
        let limit: String?
        let resets: [ResetHistoryEvent]
        let refreshed: Date?

        func compute(samples: [QuotaCyclePoint]) async -> [QuotaCycle] {
            QuotaCycle.history(local: points, samples: samples, resets: resets, selectedLimit: limit, now: .now)
        }
    }

    var body: some View {
        let input = Input(points: store.snapshot.quotaCyclePoints, limit: store.snapshot.selectedRateLimitID,
                          resets: store.resetHistory.events, refreshed: store.lastSuccessfulRefresh)
        let options = Set(cycles.map(\.minutes)).union([10_080]).sorted(by: >)
        let rows = cycles.filter { $0.minutes == minutes && range.contains($0.sampledAt) }
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("额度周期统计", systemImage: "arrow.triangle.2.circlepath").font(.headline)
                Spacer()
                if options.count > 1 {
                    Picker("额度窗口", selection: $minutes) {
                        ForEach(options, id: \.self) { value in
                            Text(value == 10_080 ? "7 天" : "\(value / 60) 小时").tag(value)
                        }
                    }.labelsHidden().pickerStyle(.segmented).frame(width: CGFloat(options.count * 78))
                } else {
                    Text("7 天额度").font(.callout).foregroundStyle(DashboardPalette.secondaryInk)
                }
            }
            if rows.isEmpty {
                Text("所选时段内暂无额度采样。记录到额度和 Token 后，这里会按重置时间分期统计。")
                    .foregroundStyle(DashboardPalette.secondaryInk).font(.callout).padding(.vertical, 6)
            } else {
                summary(rows)
                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 9) {
                    GridRow {
                        Text("采样区间").frame(maxWidth: .infinity, alignment: .leading)
                        Text("剩余额度")
                        Text("本机 Token").frame(minWidth: 106, alignment: .trailing).gridColumnAlignment(.trailing)
                        Text("满额推算").frame(minWidth: 114, alignment: .trailing).gridColumnAlignment(.trailing)
                        Text("周期状态").gridColumnAlignment(.trailing)
                    }
                    .font(.caption).foregroundStyle(DashboardPalette.secondaryInk)
                    ForEach(Array(rows.prefix(expanded ? rows.count : 5).enumerated()), id: \.offset) { _, cycle in
                        FlatDivider().gridCellUnsizedAxes(.horizontal)
                        GridRow {
                            VStack(alignment: .leading, spacing: 3) {
                                Text("\(stamp(cycle.start)) – \(stamp(cycle.sampledAt))")
                                Text("计划重置 \(stamp(cycle.resetsAt))")
                                    .font(.caption).foregroundStyle(DashboardPalette.secondaryInk)
                            }
                            VStack(alignment: .leading, spacing: 6) {
                                Text("\(percent(cycle.initialUsed)) → \(percent(cycle.used))")
                                Capsule().fill(DashboardPalette.divider)
                                    .overlay(alignment: .leading) {
                                        Capsule().fill(DashboardPalette.chart)
                                            .frame(width: 134 * max(0, cycle.used - cycle.initialUsed) / 100)
                                    }
                                    .frame(width: 134, height: 4)
                                    .accessibilityHidden(true)
                            }
                            Text(cycle.tokens.formatted()).textSelection(.enabled)
                            VStack(alignment: .trailing, spacing: 3) {
                                Text(capacity(cycle)).fontWeight(.medium).textSelection(.enabled)
                                if cycle.unmatchedPercent > 0 {
                                    Text("\(excludeIdle ? "排除" : "包含") \(cycle.unmatchedPercent.formatted(.number.precision(.fractionLength(0...2)))) 个百分点")
                                        .font(.caption).foregroundStyle(DashboardPalette.quotaColor(.yellow))
                                }
                            }
                            status(cycle)
                        }
                        .font(.callout.monospacedDigit())
                    }
                }
                if rows.count > 5 {
                    Button(expanded ? "收起" : "查看全部 \(rows.count) 个周期") { expanded.toggle() }
                        .buttonStyle(.plain).foregroundStyle(DashboardPalette.secondaryInk)
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                Toggle("排除无本机用量时段", isOn: $excludeIdle).toggleStyle(.checkbox).font(.callout)
                Text("本机至少 5 分钟没有新增 Token，且上次额度消耗后没有本机增量时，排除这段额度下降。多台机器同时使用仍可能低估。")
                Text("满额预测按各期本机 Token 增量与额度消耗比例加权，包含提前重置和进行中的周期。")
            }
            .font(.caption).foregroundStyle(DashboardPalette.secondaryInk).fixedSize(horizontal: false, vertical: true)
        }
        .task(id: input) {
            let result = await input.compute(samples: store.cycleSamples())
            guard !Task.isCancelled else { return }
            cycles = result
            if !result.contains(where: { $0.minutes == minutes }) {
                minutes = result.map(\.minutes).max() ?? 10_080
            }
        }
        .onChange(of: minutes) { expanded = false }
    }

    private func summary(_ rows: [QuotaCycle]) -> some View {
        let count = rows.filter { $0.equivalent(excludingIdle: excludeIdle) != nil }.count
        let estimate = QuotaCycle.estimate(rows, excludingIdle: excludeIdle)
        let early = rows.filter { $0.resetAt != nil && $0.used < 100 }.count
        return HStack(spacing: 18) {
            MetricRow("预计用完 100% · Token", estimate.map { "≈ " + UsageFormatters.tokens($0) } ?? "等待额度变化")
                .help(estimate.map { "预计满额 \($0.formatted()) Token，按各期实际消耗的额度加权。" } ?? "需要观察到额度消耗和对应的本机 Token 增量。")
            Divider().frame(height: 30)
            MetricRow("本机累计 · Token", UsageFormatters.tokens(rows.reduce(0) { $0 + $1.tokens }))
            Divider().frame(height: 30)
            MetricRow("参与估算 / 总周期", "\(count) / \(rows.count) 期")
            Divider().frame(height: 30)
            MetricRow("提前重置", "\(early) 期")
        }
        .padding(14).background(DashboardPalette.ink.opacity(0.04), in: RoundedRectangle(cornerRadius: 10))
    }

    private func capacity(_ cycle: QuotaCycle) -> String {
        guard let value = cycle.equivalent(excludingIdle: excludeIdle) else { return "—" }
        return (cycle.complete && (!excludeIdle || cycle.unmatchedPercent == 0) ? "" : "≈ ") + value.formatted()
    }

    private func percent(_ used: Double) -> String {
        (100 - used).formatted(.number.precision(.fractionLength(0...2))) + "%"
    }

    private func stamp(_ date: Date) -> String {
        date.formatted(.dateTime.month(.twoDigits).day(.twoDigits).hour().minute())
    }

    @ViewBuilder private func status(_ cycle: QuotaCycle) -> some View {
        if cycle.complete {
            StatusTip(text: "完整用完", icon: "checkmark.circle.fill", color: DashboardPalette.quotaColor(.green))
        } else if cycle.used == 100 {
            Text("已用完").foregroundStyle(DashboardPalette.secondaryInk)
        } else if cycle.resetAt != nil {
            StatusTip(text: "提前重置", icon: "arrow.counterclockwise", color: DashboardPalette.quotaColor(.yellow))
        } else if cycle.resetsAt <= .now {
            Text("已到期").foregroundStyle(DashboardPalette.secondaryInk)
        } else {
            StatusTip(text: "进行中", icon: "clock", color: DashboardPalette.quotaColor(.green))
        }
    }
}

private struct HistoryRecordRow: View {
    let record: HistoryRecordsPresentation.Row
    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: "clock").foregroundStyle(DashboardPalette.ink).frame(width: 20).accessibilityHidden(true)
            Text(record.id.date.formatted(.dateTime.hour().minute()))
                .font(.callout.monospacedDigit()).fixedSize().frame(minWidth: 60, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                Text(record.id.model).font(.callout.weight(.semibold)).lineLimit(1)
                Text(record.id.project.isEmpty ? "未归属工作目录" : record.id.project)
                    .font(.caption).foregroundStyle(DashboardPalette.secondaryInk).lineLimit(1)
                    .truncationMode(.middle).textSelection(.enabled)
                    .help(record.id.project)
            }
            Spacer()
            Text(UsageFormatters.tokens(record.tokens))
                .font(.callout.weight(.semibold)).monospacedDigit()
                .accessibilityLabel("\(record.tokens.formatted()) Token")
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .overlay(alignment: .bottom) { FlatDivider() }
    }
}
