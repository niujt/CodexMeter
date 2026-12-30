import SwiftUI

@MainActor
struct ProjectsUsageView: View {
    let store: UsageStore
    let pathStore: ProjectPathStore
    @Bindable var viewState: DashboardViewState
    @AppStorage("projectCostCNYPerUSD") private var exchangeRate = ""
    @State private var selection: ProjectSelection?
    @FocusState private var searchFocused: Bool
    @State private var showsPricing = false
    var showHistory: ((String, ProjectRange, String?) -> Void)?

    init(store: UsageStore, pathStore: ProjectPathStore, viewState: DashboardViewState? = nil,
         showHistory: ((String, ProjectRange, String?) -> Void)? = nil) {
        self.store = store
        self.pathStore = pathStore
        self.showHistory = showHistory
        self.viewState = viewState ?? DashboardViewState()
    }

    private var projects: [ProjectUsage] {
        let discovered: [ProjectUsage] = switch viewState.projectRange {
        case .today: store.snapshot.todayProjects
        case .sevenDays: store.snapshot.allProjects
        case .thirtyDays: store.snapshot.monthProjects
        }
        let known = Set(discovered.map(\.path))
        let followedOnly = pathStore.followedPaths
            .filter { !known.contains($0) }
            .map { ProjectUsage(path: $0, tokens: 0) }
        return discovered + followedOnly
    }

    private var yuanPerDollar: Decimal? { ProjectExchangeRate.parse(exchangeRate) }

    var body: some View {
        let projects = self.projects
        let totalTokens = projects.reduce(0) { $0 + $1.tokens }
        let followedPaths = Set(pathStore.followedPaths)
        let query = viewState.projectSearch.trimmingCharacters(in: .whitespacesAndNewlines)
        let visibleProjects = query.isEmpty ? projects : projects.filter {
            $0.name.localizedStandardContains(query) || $0.path.localizedStandardContains(query)
        }
        let visibleTokens = query.isEmpty ? totalTokens : visibleProjects.reduce(0) { $0 + $1.tokens }
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .firstTextBaseline) {
                DashboardTitle(title: "项目与用量", subtitle: "按本机会话工作目录归类，不读取项目源码。")
                Spacer()
                if let report = store.snapshot.currentUsageComparison() {
                    Button("用量对比", systemImage: "chart.bar.xaxis") {
                        UsageComparisonPresentation.shared.show(report, in: store)
                    }
                    .help("对比今天和昨天截至最近已结束整点的用量")
                } else {
                    Label("暂无同期对比", systemImage: "info.circle")
                        .font(.caption).foregroundStyle(DashboardPalette.secondaryInk)
                        .help("需要最新采样和昨天同一时段的用量记录，仅对比已结束的整点时段")
                }
                Button("添加项目目录", systemImage: "folder.badge.plus") { pathStore.addFolder() }
                    .buttonStyle(.borderedProminent)
                Button("刷新用量与账户额度", systemImage: "arrow.clockwise") {
                    Task { await store.refresh(userInitiated: true) }
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.bordered)
                .disabled(store.isRefreshing)
                .help("刷新用量与账户额度")
            }

            DashboardPanel {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 12) {
                        projectSearchField
                        Picker("时间范围", selection: $viewState.projectRange) {
                            ForEach(ProjectRange.allCases) { Text($0.title).tag($0) }
                        }
                        .pickerStyle(.segmented).labelsHidden()
                        .frame(width: 228)
                        Toggle("显示完整路径", isOn: $viewState.showsFullProjectPaths)
                            .toggleStyle(.switch).accessibilityLabel("显示完整路径")
                            .controlSize(.small)
                    }
                    HStack {
                        Text("\(visibleProjects.count) 个项目 · \(UsageFormatters.tokens(visibleTokens)) Token")
                            .font(.callout.weight(.medium)).monospacedDigit()
                        Text("占比按所选时段全部项目计算").font(.caption).foregroundStyle(DashboardPalette.secondaryInk)
                        Spacer()
                        Button {
                            showsPricing.toggle()
                        } label: {
                            HStack(spacing: 5) {
                                Text("费用估算与汇率")
                                if !exchangeRate.isEmpty, yuanPerDollar == nil {
                                    Image(systemName: "exclamationmark.triangle").foregroundStyle(DashboardPalette.quotaColor(.yellow))
                                }
                                Image(systemName: showsPricing ? "chevron.up" : "chevron.down")
                            }
                        }
                        .buttonStyle(.borderless)
                        .accessibilityValue(showsPricing ? "已展开" : "已收起")
                    }
                    if showsPricing {
                        FlatDivider()
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text("API 等价费用按标准短上下文文本单价估算，实际扣费以账单为准。")
                                Link("OpenAI 价格（\(ProjectAPICost.pricingDate) 核对）", destination: ProjectAPICost.pricingURL)
                            }
                            HStack {
                                Text("人民币折算 · 1 USD =")
                                TextField("输入汇率", text: $exchangeRate)
                                    .frame(width: 90)
                                    .accessibilityLabel("每美元折合人民币汇率")
                                Text("CNY")
                                if !exchangeRate.isEmpty, yuanPerDollar == nil {
                                    Text("请输入正数，小数点用英文句点").foregroundStyle(DashboardPalette.quotaColor(.red))
                                }
                            }
                        }
                        .font(.caption)
                        .foregroundStyle(DashboardPalette.secondaryInk)
                    }
                }
            }

            if projects.isEmpty {
                ContentUnavailableView(
                    "暂未识别到项目路径",
                    systemImage: "folder.badge.questionmark",
                    description: Text("继续使用 Codex 后会自动从会话的工作目录归类；也可以手动添加关注目录。")
                )
                .frame(maxWidth: .infinity, minHeight: 350)
            } else if visibleProjects.isEmpty {
                ContentUnavailableView {
                    Label("没有匹配的项目", systemImage: "magnifyingglass")
                } actions: {
                    Button("清除搜索", action: clearSearch)
                }
                .frame(maxWidth: .infinity, minHeight: 350)
            } else {
                LazyVStack(spacing: 0) {
                    ForEach(visibleProjects, id: \.path) { project in
                        if project.path != visibleProjects.first?.path { FlatDivider().padding(.horizontal, 18) }
                        ProjectUsageRow(
                            project: project,
                            yuanPerDollar: yuanPerDollar,
                            total: totalTokens,
                            showFullPath: viewState.showsFullProjectPaths,
                            showEstimate: showsPricing,
                            isFollowed: followedPaths.contains(project.path),
                            showDetails: { selection = ProjectSelection(path: project.path) },
                            showModel: { selection = ProjectSelection(path: project.path, model: $0) },
                            remove: {
                                pathStore.remove(project.path)
                                viewState.unfollowedPath = project.path
                            }
                        )
                    }
                }
                .dashboardSurface()
            }
        }
        .padding(28)
        .tint(DashboardPalette.accent)
        .progressViewStyle(FlatProgressStyle())
        .frame(maxWidth: 1_100, alignment: .leading)
        .onChange(of: store.context?.id) { _, _ in selection = nil }
        .sheet(item: $selection) { selection in
            let project = projects.first { $0.path == selection.path } ?? ProjectUsage(path: selection.path, tokens: 0)
            let action: (() -> Void)? = showHistory.map { navigate in
                { navigate(selection.path, viewState.projectRange, selection.model) }
            }
            if let model = selection.model {
                ProjectModelSessionsSheet(
                    project: project,
                    yuanPerDollar: yuanPerDollar,
                    model: model,
                    range: viewState.projectRange,
                    codexHome: store.context?.source.home, showHistory: action
                )
            } else {
                ProjectDetailSheet(
                    project: project,
                    yuanPerDollar: yuanPerDollar,
                    range: viewState.projectRange,
                    records: viewState.projectRange.records(store.snapshot.recentRecords, projectPath: selection.path),
                    showHistory: action
                )
            }
        }
    }

    private var projectSearchField: some View {
        HStack(spacing: 6) {
            Button("聚焦项目搜索", systemImage: "magnifyingglass") { searchFocused = true }
                .labelStyle(.iconOnly)
                .buttonStyle(.plain)
                .foregroundStyle(DashboardPalette.secondaryInk)
                .keyboardShortcut("f", modifiers: .command)
                .help("搜索项目（⌘F）")
            TextField("搜索项目名称或路径", text: $viewState.projectSearch)
                .textFieldStyle(.plain)
                .accessibilityLabel("搜索项目名称或路径")
                .focused($searchFocused)
                .onKeyPress(.escape) {
                    guard !viewState.projectSearch.isEmpty else { return .ignored }
                    clearSearch()
                    return .handled
                }
            if !viewState.projectSearch.isEmpty {
                Button("清除搜索", systemImage: "xmark.circle.fill", action: clearSearch)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.plain)
                    .foregroundStyle(DashboardPalette.secondaryInk)
                    .help("清除搜索")
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(DashboardPalette.canvas, in: RoundedRectangle(cornerRadius: 7))
        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(searchFocused ? DashboardPalette.accent : DashboardPalette.divider))
        .frame(minWidth: 145, maxWidth: .infinity)
    }

    private func clearSearch() {
        viewState.projectSearch = ""
        searchFocused = true
    }
}

enum ProjectExchangeRate {
    static func parse(_ exchangeRate: String) -> Decimal? {
        let value = exchangeRate.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.wholeMatch(of: /[0-9]{1,8}(\.[0-9]{1,8})?/) != nil,
              let rate = Decimal(string: value, locale: Locale(identifier: "en_US_POSIX")),
              rate > 0 else { return nil }
        return rate
    }
}

struct ProjectSelection: Identifiable, Hashable {
    let path: String
    var model: String? = nil
    var id: Self { self }
}

private struct ProjectUsageRow: View {
    let project: ProjectUsage
    let yuanPerDollar: Decimal?
    let total: Int
    let showFullPath: Bool
    let showEstimate: Bool
    let isFollowed: Bool
    let showDetails: () -> Void
    let showModel: (String) -> Void
    let remove: () -> Void

    private var modelShares: [(key: String, value: Int)] {
        project.modelTokens.sorted { first, second in
            if first.value != second.value { return first.value > second.value }
            return first.key < second.key
        }
    }

    private func percentage(_ tokens: Int) -> String {
        let share = Double(tokens) / Double(max(1, project.tokens))
        return share < 0.001 ? "<0.1%" : UsageFormatters.percentage(share)
    }

    var body: some View {
        let modelShares = modelShares
        let estimate = project.tokens > 0 ? project.apiCost.summary(yuanPerDollar: yuanPerDollar) : nil
        let estimateTip = estimate.map { "API 等价费用 · \($0)" }
        let detailTip = project.path.isEmpty ? "查看未归属路径的用量记录" : "查看用量记录\n\(project.path)"
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 14) {
                Button(action: showDetails) {
                    HStack(spacing: 14) {
                        Image(systemName: isFollowed ? "pin.fill" : "folder.fill")
                            .font(.title3).foregroundStyle(DashboardPalette.accent).frame(width: 28)
                            .help(isFollowed ? "已关注" : "项目目录")
                        VStack(alignment: .leading, spacing: 4) {
                            Text(project.name).font(.headline).lineLimit(1).truncationMode(.middle)
                            if showFullPath {
                                Text(project.path.isEmpty ? "会话未提供工作目录" : project.path)
                                    .font(.caption).foregroundStyle(DashboardPalette.secondaryInk).lineLimit(1)
                                    .truncationMode(.middle)
                            }
                        }
                        Spacer()
                        VStack(alignment: .trailing, spacing: 5) {
                            Text(UsageFormatters.tokens(project.tokens)).font(.headline).monospacedDigit()
                            Text("\(project.sessions) 个会话" + (project.lastActive.map { " · \($0.formatted(.dateTime.month().day().hour().minute()))" } ?? ""))
                                .font(.caption).foregroundStyle(DashboardPalette.secondaryInk)
                        }
                        VStack(alignment: .trailing, spacing: 5) {
                            Text(UsageFormatters.percentage(Double(project.tokens) / Double(max(1, total))))
                                .font(.callout.weight(.medium)).monospacedDigit()
                            ProgressView(value: Double(project.tokens), total: Double(max(1, total)))
                                .accessibilityHidden(true)
                        }.frame(width: 110)
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold)).foregroundStyle(DashboardPalette.secondaryInk)
                    }
                    .frame(minHeight: 42).contentShape(Rectangle())
                }
                .buttonStyle(DashboardRowStyle())
                .help(estimateTip.map { "\($0)\n\(detailTip)" } ?? detailTip)
                .accessibilityLabel("查看 \(project.name) 的用量记录")
                .accessibilityValue("\(UsageFormatters.tokens(project.tokens)) Token，\(project.sessions) 个会话"
                    + "，占比 \(UsageFormatters.percentage(Double(project.tokens) / Double(max(1, total))))"
                    + (estimateTip.map { "，\($0)" } ?? ""))
                .accessibilityHint(Text(verbatim: project.path))
                if isFollowed {
                    Button(action: remove) {
                        Image(systemName: "xmark.circle")
                            .frame(width: 28, height: 28).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).help("取消关注，保留本机目录和用量记录")
                    .accessibilityLabel("取消关注 \(project.name)")
                }
            }
            if showEstimate, let estimateTip {
                Text(estimateTip)
                    .font(.caption.monospacedDigit()).foregroundStyle(DashboardPalette.secondaryInk)
                    .padding(.leading, 42).textSelection(.enabled)
            }
            if !modelShares.isEmpty {
                ScrollView(.horizontal) {
                    HStack(spacing: 6) {
                        ForEach(modelShares, id: \.key) { model, tokens in
                            let tokenCount = "\(UsageFormatters.tokens(tokens)) Token"
                            let share = percentage(tokens)
                            let estimate = project.apiCost(for: model).summary(yuanPerDollar: yuanPerDollar)
                            Button { showModel(model) } label: {
                                Text("\(model) · \(tokenCount)")
                                    .font(.caption.monospacedDigit())
                            }
                            .help("占项目 Token 的 \(share)\nAPI 等价费用 · \(estimate)")
                            .accessibilityLabel("查看 \(model) 的会话用量")
                            .accessibilityValue("\(tokenCount)，占项目 Token 的 \(share)，API 等价费用 · \(estimate)")
                        }
                    }
                    .padding(2)
                }
                .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
                .buttonStyle(.bordered)
                .controlSize(.small)
                .padding(.leading, 40)
            }
        }
        .padding(.horizontal, 20).padding(.vertical, 13)
    }
}

private struct ProjectModelSessionsSheet: View {
    let project: ProjectUsage
    let yuanPerDollar: Decimal?
    let model: String
    let range: ProjectRange
    let codexHome: URL?
    var showHistory: (() -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @State private var titles: [String: String] = [:]

    private var sessions: [ProjectModelSessionUsage] { project.modelSessions[model, default: []] }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(model).font(.title2.bold()).textSelection(.enabled)
                    Text("\(project.name) · \(range.title)")
                        .foregroundStyle(DashboardPalette.secondaryInk)
                }
                Spacer()
                if let showHistory {
                    Button("查看历史", systemImage: "clock") {
                        dismiss()
                        showHistory()
                    }
                    .buttonStyle(.borderedProminent)
                }
                Button("完成") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            HStack(spacing: 18) {
                Label("\(project.modelTokens[model, default: 0].formatted()) Token", systemImage: "number")
                    .monospacedDigit()
                Label("\(sessions.count) 个会话", systemImage: "bubble.left.and.bubble.right")
            }
            .font(.callout.weight(.medium))
            ProjectCostDetail(cost: project.apiCost(for: model), yuanPerDollar: yuanPerDollar)
            FlatDivider()
            if sessions.isEmpty {
                ContentUnavailableView("所选范围内暂无会话用量", systemImage: "clock.badge.questionmark")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(sessions) { session in
                    HStack(spacing: 16) {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) {
                                Text(titles[session.id] ?? session.label)
                                    .font(.callout.weight(.medium))
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                if session.status == .deleted {
                                    Text("（会话已删除）")
                                        .font(.caption)
                                        .foregroundStyle(DashboardPalette.secondaryInk)
                                        .fixedSize()
                                } else if session.status == .archived {
                                    Text("已归档")
                                        .font(.caption)
                                        .foregroundStyle(DashboardPalette.secondaryInk)
                                        .fixedSize()
                                }
                            }
                            if titles[session.id] != nil {
                                Text(session.label)
                                    .lineLimit(1)
                                    .font(.caption)
                                    .foregroundStyle(DashboardPalette.secondaryInk)
                            }
                        }
                        .textSelection(.enabled)
                        Spacer()
                        VStack(alignment: .trailing, spacing: 4) {
                            Text("\(session.tokens.formatted()) Token").monospacedDigit()
                            Text(session.lastActive.formatted(.dateTime.month().day().hour().minute()))
                                .font(.caption)
                                .foregroundStyle(DashboardPalette.secondaryInk)
                        }
                        .fixedSize()
                    }
                    .padding(.vertical, 5)
                }
            }
        }
        .padding(22)
        .frame(width: 650, height: 460)
        .task(id: [codexHome?.path ?? ""] + sessions.map(\.id)) {
            titles = [:]
            let loaded = await CodexUsageReader.sessionTitles(for: Set(sessions.map(\.id)), codexHome: codexHome)
            if !Task.isCancelled { titles = loaded }
        }
    }
}

struct ProjectDetailSheet: View {
    let project: ProjectUsage
    let yuanPerDollar: Decimal?
    let range: ProjectRange
    let records: [UsageRecord]
    var showHistory: (() -> Void)? = nil
    @State private var copied = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text(project.name).font(.title2.bold()).lineLimit(1).truncationMode(.middle)
                Spacer()
                if !project.path.isEmpty {
                    Button(copied ? "已复制" : "复制路径", systemImage: copied ? "checkmark" : "doc.on.doc") {
                        NSPasteboard.general.clearContents()
                        copied = NSPasteboard.general.setString(project.path, forType: .string)
                    }
                    .help(project.path)
                }
                if let showHistory {
                    Button("查看历史", systemImage: "clock") {
                        dismiss()
                        showHistory()
                    }
                    .buttonStyle(.borderedProminent)
                }
                Button("完成") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Text(project.path.isEmpty ? "会话未提供工作目录" : project.path)
                .font(.caption).foregroundStyle(DashboardPalette.secondaryInk).textSelection(.enabled)
            HStack(spacing: 18) {
                Text(range.title)
                Label(UsageFormatters.tokens(project.tokens), systemImage: "number")
                Label("\(project.sessions) 个会话", systemImage: "bubble.left.and.bubble.right")
            }.font(.callout.weight(.medium))
            ProjectCostDetail(cost: project.apiCost, yuanPerDollar: yuanPerDollar)
            FlatDivider()
            VStack(alignment: .leading, spacing: 4) {
                Text("最近用量记录").font(.headline)
                Text("\(range.title) · 本机已记录 \(records.count) 条，显示最近 \(min(12, records.count)) 条")
                    .font(.caption).foregroundStyle(DashboardPalette.secondaryInk)
            }
            if records.isEmpty {
                ContentUnavailableView("所选范围内暂无用量记录", systemImage: "clock.badge.questionmark")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(Array(records.prefix(12).enumerated()), id: \.offset) { _, record in
                    HStack {
                        Text(record.model).lineLimit(1)
                        Spacer()
                        Text(UsageFormatters.tokens(record.tokens)).monospacedDigit()
                        Text(record.date.formatted(.dateTime.month().day().hour().minute()))
                            .foregroundStyle(DashboardPalette.secondaryInk)
                    }
                }
            }
            Text("按小时和模型汇总所选目录中的 Token 增量；未记录不代表消耗为 0。")
                .font(.caption).foregroundStyle(DashboardPalette.secondaryInk)
        }
        .padding(22)
        .frame(width: 600, height: 460)
        .tint(DashboardPalette.accent)
    }
}

private struct ProjectCostDetail: View {
    let cost: ProjectAPICost
    let yuanPerDollar: Decimal?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("API 等价费用 · \(cost.summary(yuanPerDollar: yuanPerDollar))")
                .monospacedDigit()
            if cost.unknownPriceTokens > 0 {
                Text("缺少适用单价 · \(cost.unknownPriceTokens.formatted()) Token")
            }
            if cost.missingBreakdownTokens > 0 {
                Text("缺少可靠用量明细 · \(cost.missingBreakdownTokens.formatted()) Token")
            }
        }
        .font(.caption)
        .foregroundStyle(DashboardPalette.secondaryInk)
    }
}

private extension ProjectAPICost {
    func summary(yuanPerDollar: Decimal?) -> String {
        guard pricedTokens > 0 else {
            return unpricedTokens > 0 ? "无法估算 · \(unpricedTokens.formatted()) Token 未计价" : "暂无可估算用量"
        }
        var amount = currency(usd, code: "USD")
        if let yuanPerDollar, let converted = cny(at: yuanPerDollar) {
            amount += " / " + currency(converted, code: "CNY")
        }
        if unpricedTokens > 0 {
            return "部分估算 \(amount) · \(unpricedTokens.formatted()) Token 未计价"
        }
        return "估算 \(amount)"
    }

    private func currency(_ amount: Decimal, code: String) -> String {
        let style = Decimal.FormatStyle.Currency(code: code).precision(.fractionLength(2...6))
        let minimum = Decimal(1) / 1_000_000
        return amount > 0 && amount < minimum ? "< " + minimum.formatted(style) : amount.formatted(style)
    }
}
