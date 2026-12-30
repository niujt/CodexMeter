import AppKit
import SwiftUI
import Testing
@testable import CodexMeter

@MainActor
struct DashboardLayoutTests {
    private actor PreviewReader: LocalUsageReading {
        nonisolated let calendar = Calendar.current
        var cacheWarning: String? { nil }
        func loadWithActivity(now: Date, codexHome: URL?, force: Bool, quotaSince: Date,
                              onFileProgress: (@Sendable (Int, Int) async -> Void)?,
                              onActivity: (@Sendable (Int, Int) async -> Void)?,
                              onProgress: (@Sendable (UsageSnapshot, Int, Int) async -> Void)?) async throws -> UsageSnapshot {
            var result = UsageSnapshot.empty
            result.lastUpdated = now.addingTimeInterval(-240)
            result.fileCount = 74
            result.sessionCount = 52
            result.today = .init(input: 7_600_000, cachedInput: 5_100_000, output: 540_000, total: 8_140_000)
            result.lastSevenDays = .init(input: 40_000_000, cachedInput: 29_000_000, output: 3_500_000, total: 43_500_000)
            result.thisMonth = .init(input: 96_000_000, cachedInput: 82_000_000, output: 8_000_000, total: 104_000_000)
            result.mainMenuRate = .init(usedPercent: 41, windowMinutes: 10080, resetsAt: now.addingTimeInterval(259200))
            result.mainRateSampledAt = result.lastUpdated
            result.skydiveQuota = .init(kind: .shared, sampledAt: now, windows: [
                .init(usedPercent: 15, windowMinutes: 300, resetsAt: now.addingTimeInterval(8200)), result.mainMenuRate
            ])
            result.replySpeedSamples = [.init(completedAt: now.addingTimeInterval(-50), outputTokens: 750, turnSeconds: 20)]
            result.dailyUsage = [4_200_000, 6_760_000, 3_700_000, 5_700_000, 9_100_000, 5_900_000, 8_140_000]
                .enumerated().map { i, count in
                    DailyUsage(date: calendar.startOfDay(for: now).addingTimeInterval(Double(i - 6) * 86400), tokens: count)
                }
            result.topModels = [
                .init(name: "gpt-6.1", tokens: 24_560_000, requests: 208, averageTurnSeconds: 129, cacheHitRate: 0.76),
                .init(name: "gpt-6", tokens: 14_840_000, requests: 139, averageTurnSeconds: 78, cacheHitRate: 0.65),
                .init(name: "gpt-5.4-mini", tokens: 4_100_000, requests: 37, averageTurnSeconds: nil, cacheHitRate: nil)
            ]
            let projects = ["Orion", "Northwind", "Atlas", "Workspace-with-a-long-local-project-name"].enumerated().map { i, name in
                let tokens = [21_000_000, 13_400_000, 6_600_000, 2_500_000][i]
                let session = ProjectModelSessionUsage(id: name, label: name, tokens: tokens, lastActive: now, status: .active)
                return ProjectUsage(path: "/demo/" + name, tokens: tokens, sessions: 1, lastActive: now,
                                    modelSessions: ["gpt-6.1": [session]])
            }
            result.allProjects = projects
            result.topProjects = projects
            result.todayProjects = projects
            result.monthProjects = projects
            result.recentRecords = projects.map { UsageRecord(date: now.addingTimeInterval(-60), project: $0.path,
                                                               model: "gpt-6.1", tokens: $0.tokens) }
            result.rateTimeline = [.init(date: now.addingTimeInterval(-60), usedPercent: 41,
                                         resetsAt: now.addingTimeInterval(259200), limitID: "codex", tokens: 8_140_000)]
            func point(_ hours: Int, _ reset: Int, _ used: Double, _ tokens: Int, minutes: Int = 10_080) -> QuotaCyclePoint {
                QuotaCyclePoint(date: now.addingTimeInterval(Double(hours) * 3600), minutes: minutes,
                                resetsAt: now.addingTimeInterval(Double(reset) * 3600),
                                limitID: "codex", used: used, tokens: tokens)
            }
            result.quotaCyclePoints = [
                point(-360, -192, 0, 0), point(-350, -192, 3, 13_433_800), point(-193, -192, 97, 0),
                point(-192, -24, 0, 0), point(-152, -24, 30, 30_000_000),
                point(-130, -24, 50, 0), point(-98, -24, 74, 24_000_000),
                point(-96, 72, 0, 0), point(-1, 72, 41, 48_140_000),
                point(-5, 3, 0, 0, minutes: 480), point(-1, 3, 54, 6_000_000, minutes: 480)
            ]
            return result
        }
    }

    @Test func dashboardAndSettingsFitCompactWindow() async throws {
        _ = NSApplication.shared
        let fixture = try APIAccountStoreTests.Fixture()
        let accounts = fixture.store()
        for provider in [APIKeychain.Provider.openAI, .deepSeek] {
            try accounts.bind(provider: provider, name: "默认账户", text: "sk-synthetic-" + UUID().uuidString)
        }
        for session in accounts.sessions.values {
            if case .openAI(let billing) = session { billing.setBudget(.standard) }
            await session.refresh(force: true)
        }
        let root = TestFixtureDirectory.root.appendingPathComponent("layout-" + UUID().uuidString)
        let sessions = root.appendingPathComponent("sessions")
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        let titles = """
        {"id":"chat-0","thread_name":"修复任务列表切换时的滚动位置"}
        {"id":"chat-1","thread_name":"检查深色模式下的图表配色和长标题在最小窗口宽度下的显示效果"}
        """
        try titles.write(to: root.appendingPathComponent("session_index.jsonl"), atomically: true, encoding: .utf8)
        for (index, name) in ["Orion", "Orion", "Workspace-with-a-long-local-project-name"].enumerated() {
            let date = Date.now.addingTimeInterval(-Double(index * 400 + 30)).ISO8601Format()
            let data = """
            {"type":"session_meta","payload":{"cwd":"/demo/\(name)","id":"chat-\(index)"}}
            {"type":"event_msg","timestamp":"\(date)","payload":{"type":"task_started"}}

            """
            try data.write(to: sessions.appendingPathComponent("rollout-\(index).jsonl"), atomically: true, encoding: .utf8)
        }
        let store = UsageStore(reader: PreviewReader(),
                               folderAccess: CodexFolderAccess(defaults: fixture.defaults, selectedURL: root),
                               defaults: fixture.defaults, effectsEnabled: false)
        await store.refresh()
        #expect(DashboardSidebar.items.map(\.0) == ["健康报告","任务监控","使用趋势","模型与效率","项目与用量",
                                                   "预测与风险","历史记录","API 用量与费用","DeepSeek 余额"])
        for dark in [false, true] {
            fixture.defaults.set(dark ? "dark" : "light", forKey: AppAppearance.preferenceKey)
            for (index, item) in DashboardSidebar.items.enumerated() {
                let view = AnalyticsDashboardView(store: store, section: item.0, accounts: accounts)
                    .defaultAppStorage(fixture.defaults)
                try await render(view, name: "page-\(index + 1)", size: .init(width: 980, height: 640), dark: dark)
                try await render(view, name: "wide-page-\(index + 1)", size: .init(width: 1080, height: 740), dark: dark)
            }
            let historyState = DashboardViewState()
            historyState.synchronizeHistoryContext(store.context?.id)
            historyState.showsAllHistoryCycles = true
            historyState.openHistory(project: "/demo/Workspace-with-a-long-local-project-name", range: .today, model: "gpt-6.1")
            for (page, name) in [(HistoryPage.usage, "filtered-history"), (.cycles, "quota-details"), (.resets, "reset-history")] {
                historyState.historyPage = page
                let details = ScrollView { HistoryRecordsView(store: store, viewState: historyState) }
                    .background(DashboardPalette.canvas).foregroundStyle(DashboardPalette.ink)
                    .tint(DashboardPalette.accent)
                    .defaultAppStorage(fixture.defaults)
                try await render(details, name: name, size: .init(width: 908, height: 640), dark: dark)
            }
            let floating = DesktopWidgetView(store: store, dismiss: {}).defaultAppStorage(fixture.defaults)
            try await render(floating, name: "floating", size: .init(width: 300, height: 320), dark: dark)
            for id in ["general", "notifications", "api", "about"] {
                fixture.defaults.set(id, forKey: SettingsView.selectedTabKey)
                let view = SettingsView(store: store, accounts: accounts).defaultAppStorage(fixture.defaults)
                try await render(view, name: "settings-\(id)", size: .init(width: 622, height: 516), dark: dark)
            }
        }
    }

    private func render(_ view: some View, name: String, size: NSSize, dark: Bool) async throws {
        let host = NSHostingView(rootView: view.environment(\.locale, Locale(identifier: "zh_CN"))
            .environment(\.colorScheme, dark ? .dark : .light))
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: true)
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = host
        window.setContentSize(size)
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(110))
        host.layoutSubtreeIfNeeded()
        #expect(host.bounds.size == size, "\(name) exceeds the window")
        #expect(host.fittingSize.width <= size.width, "\(name) needs more horizontal space")
        if let path = ProcessInfo.processInfo.environment["CODEX_HEALTH_PREVIEW_DIR"] {
            let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let file = name + (dark ? "-dark.png" : "-light.png")
            try #require(bitmap.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: path).appendingPathComponent(file))
        }
    }
}
