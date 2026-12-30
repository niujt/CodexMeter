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
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                PageHeader(title: "历史记录", subtitle: "本机用量按小时汇总，账户额度按周期记录。", store: store)
                Spacer()
                Picker("记录类型", selection: $viewState.historyPage) {
                    ForEach(HistoryPage.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
            }
            switch viewState.historyPage {
            case .usage:
                usage
            case .cycles:
                DashboardPanel {
                    QuotaCyclePanel(store: store, expanded: $viewState.showsAllHistoryCycles)
                        .id(store.context?.id)
                }
            case .resets:
                DashboardPanel { ResetHistoryView(store: store).id(store.context?.id) }
            }
        }
        .padding(28).frame(maxWidth: 1_100, alignment: .leading)
        .onAppear { viewState.synchronizeHistoryContext(store.context?.id) }
        // Keep the account sync alive even when the user is viewing local token records.
        .task(id: store.context?.id) {
            store.synchronizeContext()
            await store.resetHistory.refresh(context: store.context, force: false)
        }
    }

    @ViewBuilder private var usage: some View {
        let calendar = Calendar.current
        let history = HistoryRecordsPresentation(
            records: store.snapshot.recentRecords, range: viewState.historyRange.dateRange(calendar: calendar),
            model: viewState.historyModel, project: viewState.historyProject, calendar: calendar
        )
        LazyVStack(spacing: 0, pinnedViews: [.sectionHeaders]) {
            Section {
                historyRows(history)
            } header: {
                DashboardPanel { filters(history) }
                    .padding(.vertical, 8)
                    .background(DashboardPalette.canvas)
            }
        }
    }

    @ViewBuilder private func historyRows(_ history: HistoryRecordsPresentation) -> some View {
        if history.days.isEmpty {
            ContentUnavailableView {
                Label("没有符合条件的本地记录", systemImage: "clock.badge.questionmark")
            } description: {
                Text("当前可浏览最近 30 天内已写入 Token 计数的会话记录。")
            } actions: {
                if viewState.historyHasFilters {
                    Button("查看近 30 天全部记录", action: viewState.clearHistoryFilters)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 380)
        } else {
            LazyVStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 14) {
                    Text("时间").frame(width: 72, alignment: .leading)
                    Text("项目路径").frame(maxWidth: .infinity, alignment: .leading)
                    Text("模型").frame(width: 184, alignment: .leading)
                    Text("Token").frame(width: 104, alignment: .trailing)
                }
                .font(.caption.weight(.medium)).foregroundStyle(DashboardPalette.secondaryInk)
                .padding(.horizontal, 14).padding(.vertical, 11)
                ForEach(history.days) { day in
                    Section {
                        ForEach(day.rows) { row in
                            HistoryRecordRow(record: row)
                        }
                    } header: {
                        HStack {
                            Text(day.date.formatted(.dateTime.year().month().day().weekday())).font(.headline)
                            Spacer()
                            Text("\(day.rows.count) 条 · \(UsageFormatters.tokens(day.total)) Token")
                                .font(.caption).foregroundStyle(DashboardPalette.secondaryInk)
                        }
                        .padding(.horizontal, 14).padding(.vertical, 12)
                        .background(DashboardPalette.hover)
                        .accessibilityAddTraits(.isHeader)
                    }
                }
            }
            .dashboardSurface().clipShape(RoundedRectangle(cornerRadius: 14))
        }
    }

    private func filters(_ history: HistoryRecordsPresentation) -> some View {
        HStack(spacing: 10) {
            Picker("范围", selection: $viewState.historyRange) {
                ForEach(HistoryRange.allCases) { Text($0.title).tag($0) }
            }.pickerStyle(.segmented).labelsHidden().frame(width: 220)
            Picker("模型", selection: $viewState.historyModel) {
                Text("全部模型").tag(nil as String?)
                ForEach(history.models, id: \.self) { model in
                    Text(model == "全部模型" ? "全部模型（名称）" : model).tag(Optional(model))
                }
            }.frame(maxWidth: 164)
            Picker("项目", selection: $viewState.historyProject) {
                Text("全部项目").tag(nil as String?)
                ForEach(history.projects) { project in
                    Text(project.title).truncationMode(.middle).tag(Optional(project.id))
                }
            }.frame(maxWidth: 164)
            if viewState.historyProject != nil || viewState.historyModel != nil {
                Button("清除条件", action: viewState.clearHistorySelection)
                    .help("清除项目和模型，保留当前日期范围")
            }
            if viewState.historyHasFilters {
                Button("重置筛选", systemImage: "arrow.counterclockwise", action: viewState.clearHistoryFilters)
                    .labelStyle(.iconOnly).buttonStyle(.borderless)
                    .help("恢复近 30 天全部记录")
            }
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
        // Followed directories and model summaries can exist without hourly rows.
        // Keep their picker tags valid when a drill-down yields no matching data.
        var modelNames = Set([model].compactMap { $0 })
        var projectPaths = Set([project].compactMap { $0 })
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
    @Binding var expanded: Bool
    @State private var minutes = 10_080
    @State private var cycles: [QuotaCycle] = []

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
        let range = HistoryRange.thirtyDays.dateRange()
        let recent = cycles.filter { range.contains($0.sampledAt) }
        let rows = recent.filter { $0.minutes == minutes }
        let label = minutes == 10_080 ? "7 天" : "8 小时"
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("\(label)满额约可用").font(.headline)
                Spacer()
                if recent.contains(where: { $0.minutes == 480 }) {
                    Picker("额度周期", selection: $minutes) {
                        Text("7 天").tag(10_080)
                        Text("8 小时").tag(480)
                    }.labelsHidden().pickerStyle(.segmented).frame(width: 156)
                }
            }
            if rows.isEmpty {
                Text("暂无\(label)额度记录").foregroundStyle(DashboardPalette.secondaryInk)
            } else {
                summary(rows)
                FlatDivider()
                DisclosureGroup("查看每期用量和估算方式", isExpanded: $expanded) {
                    if expanded { details(rows) }
                }
                .font(.callout)
            }
        }
        .task(id: input) {
            let result = await input.compute(samples: store.cycleSamples())
            guard !Task.isCancelled else { return }
            cycles = result
            let available = result.filter { range.contains($0.sampledAt) }.map(\.minutes)
            if !available.contains(minutes) { minutes = available.max() ?? 10_080 }
        }
        .onChange(of: minutes) { expanded = false }
    }

    private func summary(_ rows: [QuotaCycle]) -> some View {
        let estimate = QuotaCycle.estimate(rows)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                if let estimate {
                    Text("\(tokens(estimate)) Token")
                        .font(.system(size: 28, weight: .semibold, design: .rounded))
                        .help("根据近 30 天的记录，预计满额可用 \(estimate.formatted()) Token")
                } else {
                    Text("还需要更多用量记录").font(.title3.weight(.medium))
                }
                Spacer()
                if let current = rows.first, current.resetAt == nil, current.resetsAt > .now {
                    Text("本期已用 \(tokens(current.tokens)) Token · 剩余 \(percent(current.used))")
                        .foregroundStyle(DashboardPalette.secondaryInk)
                        .help("本机 \(current.tokens.formatted()) Token，\(stamp(current.resetsAt)) 重置")
                }
            }
            if let early = rows.first(where: { $0.resetAt != nil && $0.used < 100 }),
               let value = early.equivalent() {
                Label("上次提前重置时剩余 \(percent(early.used))，按当期用量推算，满额约 \(tokens(value)) Token。",
                      systemImage: "arrow.counterclockwise")
                    .font(.callout).foregroundStyle(DashboardPalette.secondaryInk)
            }
        }
    }

    private func details(_ rows: [QuotaCycle]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 9) {
                GridRow {
                    Text("额度周期").frame(maxWidth: .infinity, alignment: .leading)
                    Text("剩余额度")
                    Text("本机已用 Token").gridColumnAlignment(.trailing)
                    Text("满额 Token").gridColumnAlignment(.trailing)
                    Text("状态").gridColumnAlignment(.trailing)
                }
                .font(.caption).foregroundStyle(DashboardPalette.secondaryInk)
                ForEach(Array(rows.enumerated()), id: \.offset) { _, cycle in
                    FlatDivider().gridCellUnsizedAxes(.horizontal)
                    GridRow {
                        Text("\(stamp(cycle.start)) – \(periodEnd(cycle))")
                            .help("计划重置 \(stamp(cycle.resetsAt))")
                        Text("\(percent(cycle.initialUsed)) → \(percent(cycle.used))")
                        Text(tokens(cycle.tokens)).help("\(cycle.tokens.formatted()) Token")
                        if let value = cycle.equivalent() {
                            Text(tokens(value)).fontWeight(.medium).help("\(value.formatted()) Token")
                        } else {
                            Text("样本不足").foregroundStyle(DashboardPalette.secondaryInk)
                        }
                        status(cycle)
                    }.font(.callout.monospacedDigit())
                }
            }
            FlatDivider()
            Text("每次重置单独计为一期，按期初和期末的额度差折算。近 30 天的估算包含本机留存的归档用量。")
        }
        .padding(.top, 12)
        .font(.caption).foregroundStyle(DashboardPalette.secondaryInk)
    }

    private func tokens(_ count: Int) -> String {
        guard count >= 10_000 else { return count.formatted() }
        let scale = count >= 100_000_000 ? 100_000_000.0 : 10_000.0
        let amount = (Double(count) / scale).formatted(.number.precision(.fractionLength(0...2)))
        return amount + (count >= 100_000_000 ? " 亿" : " 万")
    }

    private func percent(_ used: Double) -> String {
        (100 - used).formatted(.number.precision(.fractionLength(0...2))) + "%"
    }

    private func stamp(_ date: Date) -> String {
        date.formatted(.dateTime.month(.twoDigits).day(.twoDigits).hour().minute())
    }

    private func periodEnd(_ cycle: QuotaCycle) -> String {
        if cycle.used == 100 { return stamp(cycle.sampledAt) }
        if let reset = cycle.resetAt { return stamp(reset) }
        return cycle.resetsAt <= .now ? stamp(cycle.resetsAt) : "至今"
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
            Text(record.id.date.formatted(.dateTime.hour().minute()))
                .font(.callout.monospacedDigit()).frame(width: 72, alignment: .leading)
                .foregroundStyle(DashboardPalette.secondaryInk)
            Text(record.id.project.isEmpty ? "未归属工作目录" : record.id.project)
                .font(.callout).lineLimit(1).truncationMode(.middle)
                .textSelection(.enabled).help(record.id.project)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(record.id.model).font(.callout.weight(.medium)).lineLimit(1)
                .truncationMode(.middle).help(record.id.model)
                .frame(width: 184, alignment: .leading)
            Text(UsageFormatters.tokens(record.tokens))
                .font(.callout.weight(.semibold)).monospacedDigit()
                .frame(width: 104, alignment: .trailing)
                .accessibilityLabel("\(record.tokens.formatted()) Token")
                .help("\(record.tokens.formatted()) Token")
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .overlay(alignment: .bottom) { FlatDivider() }
    }
}
