import Foundation

struct RateSample: Codable, Equatable { let date: Date; let usedPercent: Double; let resetsAt: Date }

struct RateVelocity: Sendable {
    let percentPerHour: Double
    let windowsUsed: [Int]

    var description: String {
        windowsUsed.map(String.init).joined(separator: " / ")
    }
}

enum RateHistory {
    private static func key(_ scope: QuotaScope, minutes: Int) -> String {
        "codexMeter.rateHistory.v2." + scope.id + (minutes == 10_080 ? "" : ".\(minutes)")
    }
    static func append(_ rate: RateWindow, sampledAt: Date, scope: QuotaScope,
                       defaults: UserDefaults = .standard, now: Date = .now) {
        guard sampledAt >= scope.since, sampledAt <= now, rate.resetsAt > now,
              rate.usedPercent.isFinite, (0...100).contains(rate.usedPercent) else { return }
        let existing = samples(scope: scope, defaults: defaults, minutes: rate.windowMinutes)
        var retained = existing.filter { $0.date >= max(scope.since, now.addingTimeInterval(-30 * 86_400)) }
        // Never turn a repeated cached observation into a new velocity sample.
        if let last = retained.last, sampledAt <= last.date { return }
        retained.append(.init(date: sampledAt, usedPercent: rate.usedPercent, resetsAt: rate.resetsAt))
        guard retained != existing, let data = try? JSONEncoder().encode(retained) else { return }
        defaults.set(data, forKey: key(scope, minutes: rate.windowMinutes))
    }

    static func samples(scope: QuotaScope, defaults: UserDefaults = .standard, minutes: Int = 10_080) -> [RateSample] {
        (try? JSONDecoder().decode([RateSample].self, from: defaults.data(forKey: key(scope, minutes: minutes)) ?? Data())) ?? []
    }

    /// Uses actual 7-day quota changes.  Newer windows carry more weight,
    /// but missing windows never get fabricated from token totals.
    static func weightedVelocity(scope: QuotaScope, resetsAt: Date, defaults: UserDefaults = .standard, now: Date = .now) -> RateVelocity? {
        let all = samples(scope: scope, defaults: defaults).filter { $0.resetsAt == resetsAt && $0.date >= scope.since }.sorted { $0.date < $1.date }
        let windows: [(hours: Int, weight: Double)] = [(1, 0.5), (6, 0.3), (24, 0.2)]
        var weighted = 0.0
        var weights = 0.0
        var used: [Int] = []

        for window in windows {
            let cutoff = now.addingTimeInterval(-Double(window.hours) * 3_600)
            let withinWindow = all.filter { $0.date >= cutoff && $0.date <= now }
            guard let first = withinWindow.first, let last = withinWindow.last else { continue }
            let elapsed = last.date.timeIntervalSince(first.date) / 3_600
            let delta = last.usedPercent - first.usedPercent
            guard elapsed >= 1.0 / 12.0, delta > 0 else { continue }
            weighted += (delta / elapsed) * window.weight
            weights += window.weight
            used.append(window.hours)
        }
        guard weights > 0 else { return nil }
        return RateVelocity(percentPerHour: weighted / weights, windowsUsed: used)
    }
}

/// Local deltas are counted once per window. Only the interval between two
/// observed percentages can be used to extrapolate a full quota.
struct QuotaCycle: Equatable, Sendable {
    static let windows = [10_080, 480]

    // A deadline identifies a sample source; a schedule correction alone
    // is not evidence of a refill.
    private static func sameDeadline(_ lhs: Date, _ rhs: Date) -> Bool {
        abs(lhs.timeIntervalSince(rhs)) < 5 * 60
    }
    let minutes: Int
    let resetsAt: Date
    let start: Date
    let initialUsed: Double
    private(set) var sampledAt: Date
    private(set) var used: Double
    private(set) var tokens = 0
    private(set) var resetAt: Date?
    private var baseline = 0
    private var sampledTokens = 0

    private init(first: QuotaCyclePoint, percent: Double, boundary: Date? = nil) {
        minutes = first.minutes
        resetsAt = first.resetsAt
        start = boundary ?? first.date
        initialUsed = percent
        sampledAt = first.date
        used = percent
        // A first observation partway through a window is a baseline. Its
        // attached token delta may predate that observation.
        baseline = percent == 0 ? 0 : first.tokens
        tokens = first.tokens
        sampledTokens = tokens
    }

    private mutating func append(_ point: QuotaCyclePoint) {
        guard used < 100 else { return }
        tokens += point.tokens
        guard let percent = point.used else { return }
        used = percent
        sampledAt = point.date
        sampledTokens = tokens
    }

    var complete: Bool {
        initialUsed == 0 && used == 100 && tokens > 0
    }

    // Account quota continues to count even when this Mac is idle.
    var consumedPercent: Double { used - initialUsed }

    func equivalent() -> Int? {
        guard consumedPercent > 0, sampledTokens > baseline else { return nil }
        return Int(exactly: (Double(sampledTokens - baseline) * 100 / consumedPercent).rounded())
    }

    // Pool observed consumption, not the individual extrapolations. A short
    // period cut off by a reset contributes in proportion to the quota it used.
    static func estimate(_ cycles: [QuotaCycle]) -> Int? {
        let eligible = cycles.filter { $0.equivalent() != nil }
        let span = eligible.reduce(0.0) { $0 + $1.consumedPercent }
        guard span > 0 else { return nil }
        let deltas = eligible.reduce(0.0) { $0 + Double($1.sampledTokens - $1.baseline) }
        return Int(exactly: (deltas * 100 / span).rounded())
    }

    private struct Periods {
        var closed: [QuotaCycle] = []
        var current: QuotaCycle?
        var boundary: Date?
        var pendingTokens = 0

        mutating func close(at date: Date) {
            if var prior = current {
                if date < prior.resetsAt { prior.resetAt = date }
                closed.append(prior)
            }
            current = nil
            boundary = date
            pendingTokens = 0
        }

        mutating func record(_ point: QuotaCyclePoint) {
            if let cycle = current, point.date >= cycle.resetsAt {
                close(at: cycle.resetsAt)
            }

            // A concurrent session can still report the old balance after
            // redemption. Its token delta belongs to the new period by time.
            var percent = point.used
            if let prior = closed.last, prior.resetAt != nil, point.date < prior.resetsAt,
               sameDeadline(point.resetsAt, prior.resetsAt) {
                if let cycle = current {
                    if !sameDeadline(cycle.resetsAt, prior.resetsAt) { percent = nil }
                } else if let value = percent, value > 0, value >= prior.used - 2 {
                    percent = nil
                }
            }

            guard let percent else {
                if current != nil {
                    var delta = point
                    delta.used = nil
                    current?.append(delta)
                } else if boundary != nil {
                    pendingTokens += point.tokens
                }
                return
            }

            if let cycle = current {
                let moved = !sameDeadline(cycle.resetsAt, point.resetsAt)
                if moved, cycle.used == 0, cycle.initialUsed == 0, cycle.tokens == 0 {
                    // Idle polls report a sliding window before the first use.
                    current = nil
                } else if cycle.used - percent > 2 && (percent == 0 || moved || cycle.used == 100) {
                    // When no redemption record is available, require an actual
                    // balance recovery beyond the rounding noise of concurrent sessions.
                    close(at: point.date)
                }
            }
            if current == nil {
                var first = point
                first.tokens += pendingTokens
                let start = boundary.flatMap { point.date.timeIntervalSince($0) < Double(point.minutes) * 60 ? $0 : nil }
                current = QuotaCycle(first: first, percent: percent, boundary: start)
                boundary = nil
                pendingTokens = 0
            } else {
                current?.append(point)
            }
        }
    }

    static func history(local: [QuotaCyclePoint], samples: [QuotaCyclePoint], resets: [ResetHistoryEvent],
                        selectedLimit: String?, now: Date) -> [QuotaCycle] {
        let redemptions = Set(resets.filter { $0.kind == "used" || $0.kind == "redeemed" }
            .map(\.occurredAt).filter { $0 <= now }).sorted()
        var rows: [QuotaCycle] = []
        let windows = Dictionary(grouping: local, by: \.minutes)
        for minutes in Self.windows {
            let points = windows[minutes] ?? []
            let hasCanonical = points.contains { $0.limitID?.lowercased() == "codex" }
            // Older sessions may omit limit_id even when the live endpoint
            // identifies the account as Codex. Do not mix in named add-ons.
            let fallback = selectedLimit?.lowercased()
            let limit = hasCanonical ? "codex" : (fallback == "codex" ? nil : fallback)
            var relevant = points.filter { $0.limitID?.lowercased() == limit }
            if hasCanonical || limit == nil {
                relevant.append(contentsOf: samples.filter { $0.minutes == minutes })
            }
            relevant = relevant.filter {
                $0.date <= now && $0.resetsAt > $0.date && ($0.used.map { (0...100).contains($0) } ?? true)
            }.sorted {
                if $0.date != $1.date { return $0.date < $1.date }
                return $0.resetsAt < $1.resetsAt
            }

            var periods = Periods()
            var resetIndex = 0
            var index = 0
            while index < relevant.count {
                var point = relevant[index]
                index += 1
                // Parallel sessions may report the same account sample.
                while index < relevant.count, relevant[index].date == point.date,
                      sameDeadline(relevant[index].resetsAt, point.resetsAt) {
                    let next = relevant[index]
                    point.tokens += next.tokens
                    if let percent = next.used { point.used = max(point.used ?? 0, percent) }
                    index += 1
                }
                while resetIndex < redemptions.count, redemptions[resetIndex] <= point.date {
                    periods.close(at: redemptions[resetIndex])
                    resetIndex += 1
                }
                periods.record(point)
            }
            if resetIndex < redemptions.count { periods.close(at: redemptions[resetIndex]) }
            rows.append(contentsOf: periods.closed)
            if let last = periods.current { rows.append(last) }
        }
        // Before first use the service may return "now + window" on every
        // poll. These empty observations are not separate usage cycles.
        return rows.filter { $0.tokens > 0 || $0.used > 0 || $0.initialUsed > 0 }.sorted {
            if $0.start != $1.start { return $0.start > $1.start }
            return $0.minutes > $1.minutes
        }
    }
}
