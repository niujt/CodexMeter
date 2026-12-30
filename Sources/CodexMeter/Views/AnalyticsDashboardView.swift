import SwiftUI

@MainActor
struct AnalyticsDashboardView: View {
    let store: UsageStore
    @Environment(\.openSettings) private var openSettings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var focusedAccount: UUID?
    @State private var featuredProject: ProjectSelection?
    @AppStorage("projectCostCNYPerUSD") private var exchangeRate = ""
    @State private var selectedSection: String?
    private let accounts: APIAccountStore
    @State private var projectPathStore = ProjectPathStore()
    @State private var viewState = DashboardViewState()
    @Bindable private var comparison = UsageComparisonPresentation.shared
    @AppStorage(AppAppearance.preferenceKey) private var appearance = AppAppearance.system.rawValue
    @AppStorage("codexMeter.sidebarCollapsed") private var sidebarCollapsed = false

    init(store: UsageStore, section: String = "健康报告", accounts: APIAccountStore = .shared) {
        self.store = store
        self.accounts = accounts
        _selectedSection = State(initialValue: section)
    }

    private var appearanceMode: AppAppearance {
        AppAppearance(rawValue: appearance) ?? .system
    }

    var body: some View {
        VStack(spacing: 0) {
            if store.usesGrok {
                VStack(alignment: .leading, spacing: 24) {
                    HStack {
                        DashboardTitle(title: "Grok Build", subtitle: "查看 Cursor 账户的共享额度")
                        Spacer()
                        Button("切换到 Codex") { store.selectGrok(false) }
                    }
                    DashboardPanel { GrokBuildView(store: store, expanded: true) }
                }.frame(maxWidth: 720).padding(32).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .foregroundStyle(DashboardPalette.ink).tint(DashboardPalette.accent)
                    .progressViewStyle(FlatProgressStyle())
            } else {
                codexDashboard
            }
        }
        .background(DashboardPalette.canvas)
        .preferredColorScheme(appearanceMode.colorScheme)
        .task { await store.refreshIfNeeded() }
    }

    private var codexDashboard: some View {
        GeometryReader { bounds in
            let wide = DashboardSidebar.canExpand(in: bounds.size.width)
            HStack(alignment: .top, spacing: 0) {
                DashboardSidebar(selection: $selectedSection, showsTitles: wide && !sidebarCollapsed,
                                 toggleTitles: wide ? { sidebarCollapsed.toggle() } : nil)
                ScrollView {
                    detail.frame(maxWidth: .infinity, alignment: .leading)
                }
                .id(selectedSection)
                .safeAreaInset(edge: .bottom) {
                    if selectedSection == "项目与用量", let path = viewState.unfollowedPath,
                       !projectPathStore.followedPaths.contains(path) {
                        HStack(spacing: 12) {
                            Label("已取消关注 " + URL(fileURLWithPath: path).lastPathComponent,
                                  systemImage: "folder").lineLimit(1).truncationMode(.middle).help(path)
                            Button("撤销") {
                                projectPathStore.follow(path)
                                viewState.unfollowedPath = nil
                            }
                            Button("关闭", systemImage: "xmark") { viewState.unfollowedPath = nil }
                                .labelStyle(.iconOnly).buttonStyle(.plain).help("关闭提示")
                        }
                        .padding(.horizontal, 16).padding(.vertical, 9)
                        .background(.regularMaterial, in: Capsule())
                        .padding(.bottom, 12)
                    }
                }
                .onChange(of: selectedSection) { _, _ in viewState.unfollowedPath = nil }
                .transition(.opacity)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: selectedSection)
        .background(DashboardPalette.canvas)
        .foregroundStyle(DashboardPalette.ink)
        .tint(DashboardPalette.accent)
        .progressViewStyle(FlatProgressStyle())
        .preferredColorScheme(appearanceMode.colorScheme)
        .onChange(of: appearance) { _, _ in AppIconStyle.applyDockIcon() }
        .onChange(of: store.context?.id, initial: true) { _, contextID in
            viewState.synchronizeHistoryContext(contextID)
        }
        .onChange(of: store.context?.id) { _, _ in
            comparison.request = nil
            featuredProject = nil
            focusedAccount = nil
        }
        .sheet(item: $featuredProject) { selection in
            if let project = store.snapshot.topProjects.first(where: { $0.path == selection.path })
                ?? store.snapshot.allProjects.first(where: { $0.path == selection.path }) {
                ProjectDetailSheet(
                    project: project, yuanPerDollar: ProjectExchangeRate.parse(exchangeRate), range: .sevenDays,
                    records: ProjectRange.sevenDays.records(store.snapshot.recentRecords, projectPath: selection.path),
                    showHistory: { openHistory(selection.path, .sevenDays, nil) }
                )
            } else {
                VStack(spacing: 16) {
                    Label("项目用量已更新", systemImage: "folder.badge.questionmark")
                    Button("关闭") { featuredProject = nil }.keyboardShortcut(.cancelAction)
                }.padding(26)
            }
        }
        .onChange(of: TaskMonitorNavigation.shared.requested, initial: true) { _, requested in
            guard requested else { return }
            selectedSection = "任务监控"
            TaskMonitorNavigation.shared.requested = false
        }
        .onDisappear { comparison.request = nil }
        .sheet(item: $comparison.request) { request in
            if request.contextID == store.context?.id {
                UsageComparisonView(report: request.report)
            } else {
                ContentUnavailableView("数据来源已变更", systemImage: "folder")
                    .padding(30)
            }
        }
        .onChange(of: store.snapshot.recentRecords, initial: true) { _, records in
            viewState.reconcileHistoryFilters(with: records)
        }
        .navigationTitle("Codex Health")
        .toolbar {
            if #available(macOS 26.0, *) {
                refreshStatusItem.sharedBackgroundVisibility(.hidden)
            } else {
                refreshStatusItem
            }
            ToolbarItem(placement: .navigation) {
                Menu {
                    Button("切换到 Grok Build") { store.selectGrok(true) }
                } label: {
                    Text("Codex")
                }
                .help("切换额度来源")
            }
            ToolbarItem(placement: .primaryAction) {
                WeeklyReceiptButton(snapshot: store.snapshot)
            }
            ToolbarItem(placement: .primaryAction) {
                refreshControl
            }
            if #available(macOS 26.0, *) {
                ToolbarSpacer(.fixed, placement: .primaryAction)
            }
            ToolbarItemGroup(placement: .primaryAction) {
                Menu {
                    ForEach(AppAppearance.allCases) { mode in
                        Button { appearance = mode.rawValue } label: {
                            Label(mode.title, systemImage: appearance == mode.rawValue ? "checkmark" : mode.icon)
                        }
                    }
                } label: {
                    Label("外观", systemImage: appearanceMode.icon)
                }
                .help("外观 · \(appearanceMode.title)")
                Button { openSettings() } label: { Label("设置", systemImage: "gearshape") }
                    .help("设置 · ⌘,")
            }
        }
    }

    private var isAPIPage: Bool {
        selectedSection == "API 用量与费用" || selectedSection == "DeepSeek 余额"
    }

    private var displayedAccounts: [APIAccount] {
        accounts.accounts.filter { selectedSection != "DeepSeek 余额" || $0.provider == .deepSeek }
    }

    private var refreshingAccounts: Bool {
        displayedAccounts.contains { accounts.sessions[$0.id]?.isRefreshing == true }
    }

    @ViewBuilder private var refreshControl: some View {
        if isAPIPage {
            Button {
                let targets = displayedAccounts
                Task { await accounts.refreshAccounts(targets, force: true) }
            } label: {
                Label("刷新本页账户", systemImage: "arrow.clockwise")
            }
            .keyboardShortcut("r", modifiers: .command)
            .help("刷新本页所有账户，保留菜单栏选择 · ⌘R")
            .disabled(refreshingAccounts || displayedAccounts.isEmpty)
        } else {
            Menu {
                Button("刷新用量与账户额度") { Task { await store.refresh(userInitiated: true) } }
                Button("重新读取全部记录") { Task { await store.refresh(force: true, userInitiated: true) } }
            } label: {
                Label("刷新", systemImage: "arrow.clockwise")
            } primaryAction: {
                Task { await store.refresh(userInitiated: true) }
            }
            .disabled(store.isRefreshing)
            .keyboardShortcut("r", modifiers: .command)
            .help("刷新本机用量与账户额度 · ⌘R。展开可重新读取全部记录")
        }
    }

    private var refreshStatusItem: some ToolbarContent {
        ToolbarItem(placement: .principal) {
            if isAPIPage {
                Text(refreshingAccounts ? "正在查询账户…" : "本页 \(displayedAccounts.count) 个账户")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                UsageRefreshStatusView(store: store)
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(.horizontal, 8)
            }
        }
    }

    private func openHistory(_ path: String, _ range: ProjectRange, _ model: String?) {
        viewState.openHistory(project: path, range: range, model: model)
        selectedSection = "历史记录"
    }

    @ViewBuilder private var detail: some View {
        switch selectedSection ?? "健康报告" {
        case "健康报告":
            DashboardContent(
                snapshot: store.snapshot,
                errorMessage: store.errorMessage,
                isRefreshing: store.isRefreshing,
                measuredVelocity: store.measuredVelocity?.percentPerHour,
                quotaMessage: store.quotaWaitingMessage,
                chooseFolder: { store.chooseCodexFolder() },
                retry: { Task { await store.refresh(userInitiated: true) } },
                showAPIAccount: { id in
                    focusedAccount = id
                    selectedSection = accounts.accounts.first { $0.id == id }?.provider == .deepSeek
                        ? "DeepSeek 余额" : "API 用量与费用"
                },
                accounts: accounts,
                navigate: { page in
                    if page == "使用趋势" { viewState.trendGranularity = .daily }
                    if page == "项目与用量" {
                        viewState.projectRange = .sevenDays
                        viewState.projectSearch = ""
                    }
                    selectedSection = page
                },
                showProject: { featuredProject = ProjectSelection(path: $0) }
            )
            .padding(28)
            .frame(maxWidth: 1_100, alignment: .leading)
        case "任务监控":
            TaskMonitorView(store: store)
                .padding(28)
                .frame(maxWidth: 1_100, alignment: .leading)
        case "项目与用量":
            ProjectsUsageView(store: store, pathStore: projectPathStore, viewState: viewState, showHistory: openHistory)
        case "使用趋势":
            UsageTrendsView(store: store, viewState: viewState)
        case "模型与效率":
            ModelEfficiencyView(store: store)
        case "预测与风险":
            ForecastRiskView(store: store)
        case "历史记录":
            HistoryRecordsView(store: store, viewState: viewState)
        case "API 用量与费用":
            APIAccountsView(accounts: accounts, focusedAccount: focusedAccount)
        case "DeepSeek 余额":
            APIAccountsView(accounts: accounts, provider: .deepSeek, focusedAccount: focusedAccount)
        default:
            FeaturePlaceholderView(section: selectedSection ?? "健康报告")
                .frame(minHeight: 500)
        }
    }
}

private struct FeaturePlaceholderView: View {
    let section: String
    var body: some View {
        ContentUnavailableView(
            "\(section)正在实现",
            systemImage: "hammer.fill",
            description: Text("此页面不再展示模拟数据。下一步将按功能计划接入本机 Codex 记录。")
        )
        .foregroundStyle(DashboardPalette.secondaryInk)
    }
}
