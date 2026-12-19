import Foundation

struct TokenUsage: Sendable, Equatable, Codable {
    var input = 0
    var cachedInput = 0
    var output = 0
    var reasoningOutput = 0
    var total = 0

    /// Cached input is already included in input, and remains part of total usage.
    var cachedInputPortion: Int { min(max(0, input), max(0, cachedInput)) }
    var uncachedInput: Int { max(0, input) - cachedInputPortion }

    var isValidCostBreakdown: Bool {
        input >= 0 && cachedInput >= 0 && cachedInput <= input
            && output >= 0 && output <= total && input == total - output
    }

    static func + (lhs: Self, rhs: Self) -> Self {
        Self(
            input: lhs.input + rhs.input,
            cachedInput: lhs.cachedInput + rhs.cachedInput,
            output: lhs.output + rhs.output,
            reasoningOutput: lhs.reasoningOutput + rhs.reasoningOutput,
            total: lhs.total + rhs.total
        )
    }

    static func - (lhs: Self, rhs: Self) -> Self {
        Self(
            input: max(0, lhs.input - rhs.input),
            cachedInput: max(0, lhs.cachedInput - rhs.cachedInput),
            output: max(0, lhs.output - rhs.output),
            reasoningOutput: max(0, lhs.reasoningOutput - rhs.reasoningOutput),
            total: max(0, lhs.total - rhs.total)
        )
    }
}

struct RateWindow: Sendable, Equatable, Codable {
    let usedPercent: Double
    let windowMinutes: Int
    let resetsAt: Date
}

/// Shared windows are account totals. Only a named Skydive limit is product-specific.
struct SkydiveQuota: Sendable, Equatable, Codable {
    enum Kind: String, Codable {
        case shared, independent, unspecifiedSeat

        init?(plan: String?) {
            switch plan?.lowercased() {
            case "pro", "prolite", "promax", "business_premium", "self_serve_business_prolite":
                self = .shared
            case "plus", "business_standard": self = .independent
            case "business", "team": self = .unspecifiedSeat
            default: return nil
            }
        }
    }

    static func matches(_ name: String?) -> Bool {
        guard let name, name.utf8.count >= 7 else { return false }
        return name.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).contains("skydive")
    }

    let kind: Kind
    let sampledAt: Date
    let fiveHour: RateWindow?
    let weekly: RateWindow?

    init(kind: Kind, sampledAt: Date, windows: [RateWindow?]) {
        self.kind = kind
        self.sampledAt = sampledAt
        let valid = windows.compactMap { $0 }.filter {
            $0.resetsAt > sampledAt && (0...100).contains($0.usedPercent)
        }
        fiveHour = valid.first { $0.windowMinutes == 300 }
        weekly = valid.first { $0.windowMinutes == 10_080 }
    }

    var deadlines: [Date] {
        QuotaSampleState.deadlines(sampledAt: sampledAt, resetsAt: fiveHour?.resetsAt)
            + [weekly?.resetsAt].compactMap { $0 }.filter { $0 > .now }
    }
}

struct ProjectUsage: Sendable, Equatable {
    let name: String
    let path: String
    let tokens: Int
    let sessions: Int
    let lastActive: Date?
    let modelTokens: [String: Int]
    let modelCostBreakdowns: [String: TokenUsage]
    let modelSessions: [String: [ProjectModelSessionUsage]]

    init(path: String, tokens: Int, sessions: Int = 0, lastActive: Date? = nil,
         modelSessions: [String: [ProjectModelSessionUsage]] = [:],
         modelCostBreakdowns: [String: TokenUsage] = [:]) {
        self.path = path
        self.name = path.isEmpty ? "未归属路径" : URL(fileURLWithPath: path).lastPathComponent
        self.tokens = tokens
        self.sessions = sessions
        self.lastActive = lastActive
        self.modelCostBreakdowns = modelCostBreakdowns
        self.modelSessions = modelSessions
        self.modelTokens = modelSessions.mapValues { sessions in sessions.reduce(0) { $0 + $1.tokens } }
    }

    func apiCost(for model: String) -> ProjectAPICost {
        ProjectAPICost.estimate(model: model, tokens: modelTokens[model, default: 0],
                                breakdown: modelCostBreakdowns[model, default: TokenUsage()])
    }

    var apiCost: ProjectAPICost {
        let unattributed = tokens - modelTokens.values.reduce(0, +)
        return modelTokens.keys.reduce(ProjectAPICost(missingBreakdownTokens: unattributed)) {
            $0 + apiCost(for: $1)
        }
    }
}

struct ProjectModelSessionUsage: Identifiable, Sendable, Equatable {
    enum Status: Sendable, Equatable {
        case active, archived, deleted
    }

    let id: String
    let label: String
    var tokens: Int
    var lastActive: Date
    var status: Status
}

struct ModelUsage: Sendable, Equatable {
    let name: String
    let tokens: Int
    let requests: Int
    /// User prompt to final assistant reply, not network/API latency.
    let averageTurnSeconds: Double?
    /// Cached input tokens divided by all input tokens when a valid sample exists.
    let cacheHitRate: Double?
}
struct DailyUsage: Sendable, Equatable { let date: Date; let tokens: Int }
struct UsageRecord: Sendable, Equatable {
    let date: Date
    let project: String
    let model: String
    let usage: TokenUsage
    var tokens: Int { usage.total }

    init(date: Date, project: String, model: String, usage: TokenUsage) {
        self.date = date
        self.project = project
        self.model = model
        self.usage = usage
    }

    init(date: Date, project: String, model: String, tokens: Int) {
        self.init(date: date, project: project, model: model, usage: TokenUsage(total: tokens))
    }
}
/// Output throughput over a completed local turn, including thinking/tools/waiting.
struct ReplySpeedSample: Sendable, Equatable, Codable {
    let completedAt: Date
    let outputTokens: Int
    let turnSeconds: Double
}

struct RecentReplySpeed: Equatable {
    static let windowSeconds: TimeInterval = 15 * 60
    let outputTokens: Int
    let turnSeconds: Double
    let sampleCount: Int

    var tokensPerSecond: Double { Double(outputTokens) / turnSeconds }

    /// Schedule only upcoming sample expirations, coalesced to minute boundaries.
    /// Empty or fully expired data has no repeating redraw timer.
    static func refreshDates(_ samples: [ReplySpeedSample], now: Date = .now) -> [Date] {
        let future = validSamples(samples, now: now).map {
            let expiry = $0.completedAt.addingTimeInterval(windowSeconds)
            return Date(timeIntervalSinceReferenceDate: ceil(expiry.timeIntervalSinceReferenceDate / 60) * 60)
        }.filter { $0 > now && $0 <= now.addingTimeInterval(windowSeconds + 60) }
        return [now] + Set(future).sorted()
    }

    static func summarize(_ samples: [ReplySpeedSample], now: Date = .now) -> Self? {
        let valid = validSamples(samples, now: now)
        guard !valid.isEmpty else { return nil }
        return Self(outputTokens: valid.reduce(0) { $0 + $1.outputTokens },
                    turnSeconds: valid.reduce(0) { $0 + $1.turnSeconds }, sampleCount: valid.count)
    }

    private static func validSamples(_ samples: [ReplySpeedSample], now: Date) -> [ReplySpeedSample] {
        let start = now.addingTimeInterval(-windowSeconds)
        return samples.filter {
            $0.completedAt > start && $0.completedAt <= now
                && $0.outputTokens > 0 && $0.turnSeconds.isFinite
                && $0.turnSeconds > 0 && $0.turnSeconds <= 3_600
        }
    }
}
/// A locally observed seven-day quota window. It contains no conversation content.
struct RateTimelineEvent: Sendable, Equatable {
    let date: Date
    let usedPercent: Double
    let resetsAt: Date
    let limitID: String?
    var tokens: Int = 0
}

/// A local token delta and/or a quota sample. The same delta can apply to both
/// windows, but never contributes twice within a window.
struct QuotaCyclePoint: Equatable, Sendable {
    let date: Date
    let minutes: Int
    let resetsAt: Date
    let limitID: String?
    var used: Double?
    var tokens: Int = 0
}

struct UsageSnapshot: Sendable, Equatable {
    var allProjects: [ProjectUsage] = []
    var topProjects: [ProjectUsage] = []
    var todayProjects: [ProjectUsage] = []
    var monthProjects: [ProjectUsage] = []
    var topModels: [ModelUsage] = []
    var panelModels: [ModelUsage] = []
    var dailyUsage: [DailyUsage] = []
    var recentRecords: [UsageRecord] = []
    var usageComparison: UsageComparison?
    var replySpeedSamples: [ReplySpeedSample] = []
    var rateTimeline: [RateTimelineEvent] = []
    var quotaCyclePoints: [QuotaCyclePoint] = []
    var today = TokenUsage()
    var lastSevenDays = TokenUsage()
    var thisMonth = TokenUsage()
    var allTime = TokenUsage()
    var primaryRate: RateWindow?
    var secondaryRate: RateWindow?
    var mainMenuRate: RateWindow?
    var sparkRate: RateWindow?
    var skydiveQuota: SkydiveQuota?

    mutating func observeSkydive(_ candidate: SkydiveQuota?, at now: Date) {
        guard let candidate, candidate.sampledAt <= now else { return }
        if let current = skydiveQuota {
            // A regular Plus/Business observation carries no trial balance of its own.
            func hasIndependentRate(_ value: SkydiveQuota) -> Bool {
                value.kind == .independent && [value.fiveHour, value.weekly].contains { ($0?.resetsAt ?? .distantPast) > now }
            }
            if current.kind != .shared, candidate.kind != .shared,
               hasIndependentRate(current) != hasIndependentRate(candidate) {
                guard hasIndependentRate(candidate) else { return }
            } else if current.sampledAt >= candidate.sampledAt { return }
        }
        skydiveQuota = candidate
    }

    var primaryRateSampledAt: Date?
    var mainRateSampledAt: Date?
    var sparkRateSampledAt: Date?
    var mainRateIsCached = false
    var sparkRateIsCached = false
    var selectedRateLimitID: String?
    var currentContextUsed = 0
    var contextWindow = 0
    var lastUpdated: Date?
    var sessionCount = 0
    var readWarning: String?
    var fileCount = 0
    var dataPath = ""
    var dataDirectoryExists = false

    static let empty = Self()

    func currentSevenDayRate(at now: Date = .now) -> RateWindow? {
        let rate = sevenDayRate
        return QuotaSampleState(percent: rate?.usedPercent, sampledAt: mainRateSampledAt,
                                resetsAt: rate?.resetsAt, now: now).currentPercent == nil ? nil : rate
    }

    var quotaDisplayDeadlines: [Date] {
        QuotaSampleState.deadlines(sampledAt: mainRateSampledAt, resetsAt: sevenDayRate?.resetsAt)
            + QuotaSampleState.deadlines(sampledAt: primaryRateSampledAt, resetsAt: primaryRate?.resetsAt)
            + QuotaSampleState.deadlines(sampledAt: sparkRateSampledAt, resetsAt: sparkRate?.resetsAt)
            + (skydiveQuota?.deadlines ?? [])
    }

    func quotaRunway(measuredVelocity: Double?, at now: Date = .now) -> QuotaRunway {
        let rate = sevenDayRate
        let sample = QuotaSampleState(percent: rate?.usedPercent, sampledAt: mainRateSampledAt,
                                      resetsAt: rate?.resetsAt, now: now)
        return QuotaRunway.evaluate(sample: sample, windowMinutes: rate?.windowMinutes, measuredVelocity: measuredVelocity)
    }
}

/// Shared interpretation for the dashboard headline and forecast cards.
enum QuotaHealth: Equatable {
    case waiting, insufficient, critical, watch, healthy

    static func evaluate(rate: RateWindow?, percentPerHour: Double?, now: Date = .now) -> Self {
        guard let rate, rate.resetsAt > now else { return .waiting }
        let remaining = max(0, 100 - rate.usedPercent)
        if remaining < 20 { return .critical }
        guard let speed = percentPerHour, speed.isFinite, speed > 0 else { return .insufficient }
        if remaining / speed < (rate.windowMinutes == 10_080 ? RunwayProjection.requiredHours(until: rate.resetsAt, from: now) : rate.resetsAt.timeIntervalSince(now) / 3_600) || remaining < 50 { return .watch }
        return .healthy
    }

    static func velocity(rate: RateWindow?, measured: Double?, now: Date = .now) -> Double? {
        if let measured, measured.isFinite, measured > 0 { return measured }
        guard let rate else { return nil }
        return QuotaRunway.velocity(usedPercent: rate.usedPercent, windowMinutes: rate.windowMinutes,
                                    resetsAt: rate.resetsAt, measured: nil, now: now)
    }

    var title: String {
        switch self {
        case .waiting: "等待新周期数据"
        case .insufficient: "样本不足"
        case .critical: "额度紧张"
        case .watch: "需要关注"
        case .healthy: "额度状态健康"
        }
    }

    var detail: String {
        switch self {
        case .waiting: "获取新周期的额度采样后再评估。"
        case .insufficient: "暂时无法判断能否支撑到重置。"
        case .critical: "剩余额度不足 20%，请留意后续消耗。"
        case .watch: "额度余量偏低或预计在重置前耗尽。"
        case .healthy: "按当前估算，额度可支撑到重置。"
        }
    }
}
