import Foundation
import Testing
@testable import CodexMeter

struct DashboardInteractionTests {
    private func date(_ value: String) -> Date { ISO8601DateFormatter().date(from: value)! }

    private func calendar(_ zone: String) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: zone)!
        return calendar
    }

    @Test @MainActor func sidebarPreservesCompactContentWidth() {
        #expect(!DashboardSidebar.canExpand(in: 980))
        #expect(!DashboardSidebar.canExpand(in: 1075))
        #expect(DashboardSidebar.canExpand(in: 1076))
        #expect(DashboardSidebar.canExpand(in: 1280))
        #expect(DashboardSidebar.items.count == 9)
    }

    @Test func taskFiltersShareTheMonitorsWarningThreshold() {
        let now = Date.now
        let tasks = [
            MonitoredTask(id: "busy", project: "A", phase: .running, lastActivity: now.addingTimeInterval(-599)),
            MonitoredTask(id: "stalled", project: "A", phase: .tool, lastActivity: now.addingTimeInterval(-600)),
            MonitoredTask(id: "input", project: "B", phase: .waiting, lastActivity: now.addingTimeInterval(-3600)),
            MonitoredTask(id: "done", project: "B", phase: .completed, lastActivity: now),
            MonitoredTask(id: "errors", project: "C", phase: .stopped, lastActivity: now, repeatedError: true),
            MonitoredTask(id: "failed", project: "C", phase: .failed, lastActivity: now)
        ]
        func ids(_ filter: TaskMonitorFilter) -> [String] {
            tasks.filter { filter.includes($0, at: now) }.map(\.id)
        }
        #expect(ids(.all) == tasks.map(\.id))
        #expect(ids(.active) == ["busy", "stalled", "input"])
        #expect(ids(.attention) == ["stalled", "errors", "failed"])
    }

    @Test func modelSortPreservesTiesAndDistinguishesZeroFromMissing() {
        let a = ModelUsage(name: "A", tokens: 3, requests: 0, averageTurnSeconds: nil, cacheHitRate: 0)
        let b = ModelUsage(name: "B", tokens: 1, requests: 2, averageTurnSeconds: 10, cacheHitRate: nil)
        let c = ModelUsage(name: "C", tokens: 1, requests: 1, averageTurnSeconds: 14, cacheHitRate: 0.8)
        #expect(ModelRanking.tokens.ordered([b, c, a]) == [a, b, c])
        #expect(ModelRanking.requests.ordered([a, b, c]) == [b, c, a])
        #expect(ModelRanking.duration.ordered([a, b, c]) == [c, b, a])
        #expect(ModelRanking.cache.ordered([a, b, c]) == [c, a, b])
    }

    @Test @MainActor func restoringFollowedDirectoryPreservesSortAndDoesNotDuplicateIt() throws {
        let defaults = try #require(UserDefaults(suiteName: "CodexMeterTests.Followed." + UUID().uuidString))
        let paths = ProjectPathStore(defaults: defaults)
        paths.follow("/example/B")
        paths.follow("/example/A")
        paths.remove("/example/A")
        #expect(paths.followedPaths == ["/example/B"])
        paths.follow("/example/A")
        paths.follow("/example/A")
        #expect(ProjectPathStore(defaults: defaults).followedPaths == ["/example/A", "/example/B"])
    }

    @Test @MainActor func historyResetRestoresDefaultsWithoutChangingProjectPage() {
        let state = DashboardViewState()
        #expect(!state.historyHasFilters)
        state.historyRange = .sevenDays
        #expect(state.historyHasFilters)
        state.historyProject = "/test/one"
        state.historyModel = "all"
        state.projectSearch = "one"
        state.clearHistoryFilters()
        #expect(!state.historyHasFilters)
        #expect(state.historyRange == .thirtyDays)
        #expect(state.historyProject == nil)
        #expect(state.historyModel == nil)
        #expect(state.projectSearch == "one")
    }

    @Test func projectDetailsRespectSelectedCalendarDaysAndProject() {
        let calendar = calendar("America/Los_Angeles")
        let now = date("2026-03-09T12:00:00-07:00")
        let dates = [
            "2026-03-09T00:00:00-07:00", // Today.
            "2026-03-03T00:00:00-08:00", // First of seven local days, before DST.
            "2026-03-02T23:00:00-08:00", // Outside seven days.
            "2026-02-08T00:00:00-08:00", // First of thirty local days.
            "2026-02-07T23:00:00-08:00", // Outside thirty days.
            "2026-03-09T13:00:00-07:00"  // Future data must not enter the detail.
        ].map(date)
        var records = dates.enumerated().map {
            UsageRecord(date: $0.element, project: "/work/app", model: "main", tokens: $0.offset + 1)
        }
        records.append(UsageRecord(date: dates[0], project: "/other/app", model: "main", tokens: 100))

        let today = ProjectRange.today.records(records, projectPath: "/work/app", now: now, calendar: calendar)
        let week = ProjectRange.sevenDays.records(records, projectPath: "/work/app", now: now, calendar: calendar)
        let month = ProjectRange.thirtyDays.records(records, projectPath: "/work/app", now: now, calendar: calendar)
        #expect(today.map(\.tokens) == [1])
        #expect(week.map(\.tokens) == [1, 2])
        #expect(month.map(\.tokens) == [1, 2, 3, 4])
        #expect(ProjectRange.thirtyDays.records(records, projectPath: "/missing", now: now, calendar: calendar).isEmpty)
    }

    @MainActor @Test func drillDownSelectsUsageAndClearingKeepsPeriod() {
        let state = DashboardViewState()
        state.synchronizeHistoryContext("source")
        state.historyPage = .cycles
        state.historyModel = "old"
        state.openHistory(project: "/alpha", range: .today)
        #expect(state.historyPage == .usage)
        #expect(state.historyRange.days == 1)
        #expect(state.historyProject == "/alpha")
        #expect(state.historyModel == nil)
        state.historyPage = .resets
        state.openHistory(project: "", range: .sevenDays, model: "main")
        #expect(state.historyPage == .usage)
        #expect(state.historyProject == "")
        #expect(state.historyModel == "main")
        state.clearHistorySelection()
        #expect(state.historyRange.days == 7)
        #expect(state.historyProject == nil && state.historyModel == nil)
        state.clearHistoryFilters()
        #expect(state.historyRange.days == 30 && !state.historyHasFilters)
    }

    @Test func historyUsesTheSameLocalCalendarDaysAsProjectDetails() {
        for zone in ["Asia/Shanghai", "America/Los_Angeles"] {
            let calendar = calendar(zone)
            let now = date("2026-03-09T12:00:00-07:00")
            for historyRange in HistoryRange.allCases {
                let range = historyRange.dateRange(now: now, calendar: calendar)
                let expectedStart = calendar.date(byAdding: .day, value: -(historyRange.days - 1),
                                                  to: calendar.startOfDay(for: now))!
                #expect(range.lowerBound == expectedStart)
                #expect(range.upperBound == now)
                #expect(range.contains(expectedStart))
                #expect(!range.contains(expectedStart.addingTimeInterval(-1)))
                #expect(!range.contains(now.addingTimeInterval(1)))

                let records = [expectedStart, expectedStart.addingTimeInterval(-1), now, now.addingTimeInterval(1)]
                    .enumerated().map { UsageRecord(date: $0.element, project: "/app", model: "main", tokens: $0.offset + 1) }
                let projectRecords = historyRange.records(records, projectPath: "/app", now: now, calendar: calendar)
                #expect(records.filter { range.contains($0.date) }.map(\.tokens).sorted()
                        == projectRecords.map(\.tokens).sorted())
            }
        }
        let calendar = calendar("America/Los_Angeles")
        let range = HistoryRange.sevenDays.dateRange(now: date("2026-03-09T12:00:00-07:00"), calendar: calendar)
        #expect(range.lowerBound == date("2026-03-03T00:00:00-08:00"))
    }

    @Test @MainActor func historyContextChangesResetFiltersEvenWhileAnotherPageIsVisible() {
        let state = DashboardViewState()
        state.synchronizeHistoryContext("directory-a/account-a")
        state.historyModel = "main"
        state.historyProject = "/project-a"
        state.historyRange = .sevenDays
        state.showsAllHistoryCycles = true

        // Root view synchronization does not depend on the history page being present.
        state.synchronizeHistoryContext("directory-b/account-b")
        #expect(state.historyModel == nil)
        #expect(state.historyProject == nil)
        #expect(!state.showsAllHistoryCycles)
        #expect(state.historyRange == .sevenDays)

        state.historyModel = "spark"
        state.historyProject = "/project-b"
        state.showsAllHistoryCycles = true
        // Re-entering a page or receiving an unchanged context preserves its filters.
        state.synchronizeHistoryContext("directory-b/account-b")
        #expect(state.historyModel == "spark")
        #expect(state.historyProject == "/project-b")
        #expect(state.showsAllHistoryCycles)

        state.synchronizeHistoryContext(nil)
        #expect(state.historyModel == nil)
        #expect(state.historyProject == nil)
    }

    @Test @MainActor func historyReconciliationOnlyResetsSelectionsMissingFromLoadedRecords() {
        let state = DashboardViewState()
        state.synchronizeHistoryContext("same-context")
        state.historyModel = "main"
        state.historyProject = "/expired-project"
        let records = [UsageRecord(date: .now, project: "/current-project", model: "main", tokens: 10)]
        state.reconcileHistoryFilters(with: records)
        #expect(state.historyModel == "main")
        #expect(state.historyProject == nil)
        state.reconcileHistoryFilters(with: [])
        #expect(state.historyModel == nil)
        #expect(state.historyProject == nil)
    }

    @Test func historyCombinesSameHourAndPreservesDistinctModelsAndDirectories() {
        let calendar = calendar("Asia/Shanghai")
        let first = date("2026-10-23T11:00:00+08:00")
        let last = date("2026-10-24T10:00:00+08:00")
        let records = [
            UsageRecord(date: first, project: "/a/app", model: "main", tokens: 4),
            UsageRecord(date: last, project: "/b/app", model: "main", tokens: 8),
            UsageRecord(date: first, project: "/a/app", model: "spark", tokens: 2),
            UsageRecord(date: first, project: "/b/app", model: "main", tokens: 7),
            UsageRecord(date: first, project: "/a/app", model: "main", tokens: 12),
            UsageRecord(date: last.addingTimeInterval(3_600), project: "/future/notes", model: "future", tokens: 50)
        ]
        let history = HistoryRecordsPresentation(records: records, range: first...last,
                                                 model: nil, project: nil, calendar: calendar)
        #expect(history.rowCount == 4)
        #expect(history.total == 33)
        #expect(history.days.map(\.date) == [calendar.startOfDay(for: last), calendar.startOfDay(for: first)])
        #expect(history.days.map(\.total) == [8, 25])
        #expect(history.days.last?.rows.map(\.tokens) == [16, 2, 7])
        #expect(history.projects.map(\.title) == ["/a/app", "/b/app", "notes"])
        #expect(history.models == ["future", "main", "spark"])
    }

    @Test @MainActor func historyFiltersTreatAllAndEmptyProjectAsSeparateSelections() {
        let now = date("2026-10-24T10:00:00+08:00")
        let records = [
            UsageRecord(date: now, project: "", model: "全部", tokens: 6),
            UsageRecord(date: now, project: "/app", model: "全部", tokens: 5),
            UsageRecord(date: now, project: "", model: "main", tokens: 8)
        ]
        let state = DashboardViewState()
        state.historyModel = "全部"
        state.historyProject = ""
        state.reconcileHistoryFilters(with: records)
        #expect(state.historyModel == "全部")
        #expect(state.historyProject == "")

        let history = HistoryRecordsPresentation(records: records, range: now...now,
                                                 model: state.historyModel, project: state.historyProject,
                                                 calendar: calendar("Asia/Shanghai"))
        #expect(history.rowCount == 1)
        #expect(history.total == 6)
        #expect(history.projects.first?.title == "未归属路径")
    }

    @Test func emptyDrillDownStillNamesTheSelectedProjectAndModel() {
        let now = Date()
        let history = HistoryRecordsPresentation(
            records: [UsageRecord(date: now, project: "/one/app", model: "other", tokens: 7)],
            range: now...now, model: "no-hourly-sample", project: "/two/app", calendar: .current
        )
        #expect(history.models.contains("no-hourly-sample"))
        #expect(history.projects.map(\.title) == ["/one/app", "/two/app"])
        #expect(history.rowCount == 0 && history.total == 0)
    }

    @Test func hourlySeriesKeepsGapsDistinctFromExplicitZeroAndAggregatesModels() {
        let calendar = calendar("Asia/Shanghai")
        let now = date("2026-10-24T10:35:00+08:00")
        let records = [
            UsageRecord(date: date("2026-10-23T10:59:00+08:00"), project: "/a", model: "main", tokens: 900),
            UsageRecord(date: date("2026-10-23T11:15:00+08:00"), project: "/a", model: "main", tokens: 20),
            UsageRecord(date: date("2026-10-23T11:45:00+08:00"), project: "/b", model: "spark", tokens: 30),
            UsageRecord(date: date("2026-10-23T12:01:00+08:00"), project: "/a", model: "main", tokens: 0),
            UsageRecord(date: date("2026-10-24T10:10:00+08:00"), project: "/a", model: "main", tokens: 8),
            UsageRecord(date: date("2026-10-24T10:50:00+08:00"), project: "/a", model: "main", tokens: 900)
        ]
        let points = TrendSeries.hourly(records: records, now: now, calendar: calendar)
        #expect(points.count == 24)
        #expect(points.first?.date == date("2026-10-23T11:00:00+08:00"))
        #expect(points.last?.date == date("2026-10-24T10:00:00+08:00"))
        #expect(points[0].tokens == 50)
        #expect(points[1].tokens == 0)
        #expect(points[2].tokens == nil)
        #expect(points[23].tokens == 8)
        #expect(TrendSeries.hourly(records: [], now: now, calendar: calendar).allSatisfy { $0.tokens == nil })
    }

    @Test func hourlySeriesSkipsMissingSpringHourAndPreservesBothFallHours() {
        let calendar = calendar("America/Los_Angeles")
        let spring = TrendSeries.hourly(records: [], now: date("2026-03-08T04:30:00-07:00"), calendar: calendar)
        #expect(spring.count == 24)
        #expect(Set(spring.map(\.date)).count == 24)
        let springDayHours = spring.filter { calendar.component(.day, from: $0.date) == 8 }
            .map { calendar.component(.hour, from: $0.date) }
        #expect(springDayHours == [0, 1, 3, 4])

        let firstOne = date("2026-11-01T01:00:00-07:00")
        let secondOne = date("2026-11-01T01:00:00-08:00")
        let records = [
            UsageRecord(date: firstOne.addingTimeInterval(900), project: "/a", model: "main", tokens: 10),
            UsageRecord(date: secondOne.addingTimeInterval(900), project: "/a", model: "main", tokens: 20)
        ]
        let fall = TrendSeries.hourly(records: records, now: date("2026-11-01T04:30:00-08:00"), calendar: calendar)
        #expect(fall.count == 24)
        #expect(Set(fall.map(\.date)).count == 24)
        let repeated = fall.filter {
            calendar.component(.day, from: $0.date) == 1 && calendar.component(.hour, from: $0.date) == 1
        }
        #expect(repeated.map(\.date) == [firstOne, secondOne])
        #expect(repeated.map(\.tokens) == [10, 20])
    }
}
