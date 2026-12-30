import Foundation
import Observation

/// Kept by the dashboard window so navigating away does not discard page filters.
@MainActor
@Observable
final class DashboardViewState {
    var projectRange = ProjectRange.sevenDays
    var projectSearch = ""
    var unfollowedPath: String?
    var showsFullProjectPaths = false
    var trendGranularity = TrendGranularity.daily
    var historyPage = HistoryPage.usage
    var historyRange = HistoryRange.thirtyDays
    var historyModel: String?
    var historyProject: String?
    var showsAllHistoryCycles = false

    @ObservationIgnored private var historyContextID: String?
    @ObservationIgnored private var hasHistoryContext = false

    var historyHasFilters: Bool {
        historyRange != .thirtyDays || historyModel != nil || historyProject != nil
    }

    func openHistory(project: String, range: ProjectRange, model: String? = nil) {
        historyPage = .usage
        historyRange = range
        historyProject = project
        historyModel = model
    }

    func clearHistoryFilters() {
        historyRange = .thirtyDays
        clearHistorySelection()
    }

    func clearHistorySelection() {
        historyModel = nil
        historyProject = nil
    }

    /// Observe from the dashboard root, including while another page is visible.
    func synchronizeHistoryContext(_ contextID: String?) {
        guard !hasHistoryContext || historyContextID != contextID else { return }
        hasHistoryContext = true
        historyContextID = contextID
        clearHistorySelection()
        showsAllHistoryCycles = false
    }

    /// A model or project can also disappear as the local 30-day window advances.
    func reconcileHistoryFilters(with records: [UsageRecord]) {
        if let historyModel, !records.contains(where: { $0.model == historyModel }) {
            self.historyModel = nil
        }
        if let historyProject, !records.contains(where: { $0.project == historyProject }) {
            self.historyProject = nil
        }
    }
}

enum CalendarDayWindow {
    /// Include today and the preceding local calendar days, never future records.
    static func range(days: Int, now: Date = .now, calendar: Calendar = .current) -> ClosedRange<Date> {
        let today = calendar.startOfDay(for: now)
        let start = calendar.date(byAdding: .day, value: -max(0, days - 1), to: today) ?? today
        return start...now
    }
}

enum ProjectRange: String, CaseIterable, Identifiable {
    case today, sevenDays, thirtyDays
    var id: String { rawValue }
    var title: String { switch self { case .today: "今天"; case .sevenDays: "近 7 天"; case .thirtyDays: "近 30 天" } }

    var days: Int { switch self { case .today: 1; case .sevenDays: 7; case .thirtyDays: 30 } }

    func dateRange(now: Date = .now, calendar: Calendar = .current) -> ClosedRange<Date> {
        CalendarDayWindow.range(days: days, now: now, calendar: calendar)
    }

    /// Match the reader's calendar-day windows, including the current day.
    func records(_ records: [UsageRecord], projectPath: String, now: Date = .now,
                 calendar: Calendar = .current) -> [UsageRecord] {
        let range = dateRange(now: now, calendar: calendar)
        return records.filter { $0.project == projectPath && range.contains($0.date) }
            .sorted {
                if $0.date != $1.date { return $0.date > $1.date }
                return $0.model < $1.model
            }
    }
}

enum TrendGranularity: String, CaseIterable, Identifiable {
    case daily, hourly
    var id: String { rawValue }
    var title: String { self == .daily ? "按天" : "近 24 小时" }
}

/// Project drill-down and the history picker use exactly the same local-day boundaries.
typealias HistoryRange = ProjectRange

enum HistoryPage: String, CaseIterable {
    case usage = "用量明细"
    case cycles = "额度周期"
    case resets = "重置记录"
}
