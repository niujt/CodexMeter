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
        let rateTimeline = store.snapshot.rateTimeline.filter { range.contains($0.date) }
        VStack(alignment: .leading, spacing: 20) {
            PageHeader(title: "历史记录", subtitle: "按小时、模型和工作目录汇总 Token 增量，不保存或展示会话正文。", store: store)
            DashboardPanel {
                ResetHistoryView(store: store)
            }
            DashboardPanel { filters(history) }
            if !rateTimeline.isEmpty {
                DashboardPanel {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Label("7 天额度周期时间线", systemImage: "arrow.triangle.2.circlepath")
                                .font(.headline)
                            Spacer()
                            Text("按重置周期合并 · 仅本机记录")
                                .font(.caption)
                                .foregroundStyle(DashboardPalette.secondaryInk)
                        }
                        ForEach(Array(rateTimeline.prefix(viewState.showsAllHistoryCycles ? rateTimeline.count : 10).enumerated()), id: \.offset) { index, event in
                            ResetTimelineRow(event: event, isLatest: index == 0 && event.resetsAt > .now)
                        }
                        if rateTimeline.count > 10 {
                            Button(viewState.showsAllHistoryCycles ? "收起" : "更多（剩余 \(rateTimeline.count - 10) 个）") {
                                viewState.showsAllHistoryCycles.toggle()
                            }
                            .buttonStyle(.plain).foregroundStyle(DashboardPalette.secondaryInk)
                        }
                    }
                }
            }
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
            Picker("范围", selection: $viewState.historyRange) {
                ForEach(HistoryRange.allCases) { Text($0.title).tag($0) }
            }.pickerStyle(.segmented).labelsHidden().frame(width: 200)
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

private struct ResetTimelineRow: View {
    let event: RateTimelineEvent
    let isLatest: Bool

    private var used: Int { Int(event.usedPercent.rounded()) }
    private var remaining: Int { max(0, 100 - used) }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: isLatest ? "clock.arrow.circlepath" : "circle.fill")
                .font(.callout)
                .foregroundStyle(isLatest ? DashboardPalette.quotaColor(.green) : DashboardPalette.secondaryInk)
                .frame(width: 20, height: 20)
            VStack(alignment: .leading, spacing: 3) {
                Text(isLatest ? "当前额度周期" : "已观察到的额度周期")
                    .font(.callout.weight(.semibold))
                Text("本周期累计 \(UsageFormatters.tokens(event.tokens)) Token · 本机已记录")
                    .font(.callout.monospacedDigit().weight(.medium))
                    .help("按本地 Token 增量统计；重置时间改变后单独累计，不包含其他设备或未记录的使用量。")
                Text("最近采样 \(event.date.formatted(.dateTime.month().day().hour().minute())) · 已用 \(used)% · 剩余 \(remaining)%")
                    .font(.caption)
                    .foregroundStyle(DashboardPalette.secondaryInk)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 3) {
                Text("重置时间")
                    .font(.caption2)
                    .foregroundStyle(DashboardPalette.secondaryInk)
                Text(event.resetsAt.formatted(.dateTime.month().day().hour().minute()))
                    .font(.caption.monospacedDigit().weight(.semibold))
            }
        }
        .padding(.vertical, 7)
        .overlay(alignment: .bottom) {
            if !isLatest { FlatDivider() }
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
