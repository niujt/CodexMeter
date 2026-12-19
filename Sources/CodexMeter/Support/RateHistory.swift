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

    // Local and live observations can disagree by seconds about the same reset.
    // Compare with the first deadline so small shifts cannot accumulate.
    private static func sameDeadline(_ lhs: Date, _ rhs: Date) -> Bool {
        abs(lhs.timeIntervalSince(rhs)) < 60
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
    private var hasDecrease = false
    private var lastLocalToken: Date?
    private var tokensAtLastIncrease = 0
    private(set) var unmatchedPercent = 0.0

    private init(first: QuotaCyclePoint, percent: Double) {
        minutes = first.minutes
        resetsAt = first.resetsAt
        start = first.date
        initialUsed = percent
        sampledAt = start
        used = percent
        // A first observation partway through a window is a baseline. Its
        // attached token delta may predate that observation.
        baseline = percent == 0 ? 0 : first.tokens
        tokens = first.tokens
        sampledTokens = tokens
        tokensAtLastIncrease = baseline
        if first.tokens > 0 { lastLocalToken = first.date }
    }

    private mutating func append(_ point: QuotaCyclePoint) {
        guard used < 100 else { return }
        tokens += point.tokens
        if point.tokens > 0 { lastLocalToken = point.date }
        guard let percent = point.used else { return }
        if percent < used { hasDecrease = true }
        if percent > used {
            // A quota update can lag its local token event. Keep pending deltas
            // across flat samples and leave a grace period for delayed updates.
            if tokens == tokensAtLastIncrease,
               point.date.timeIntervalSince(lastLocalToken ?? start) >= 5 * 60 {
                unmatchedPercent += percent - used
            }
            tokensAtLastIncrease = tokens
        }
        used = percent
        sampledAt = point.date
        sampledTokens = tokens
    }

    var complete: Bool {
        initialUsed == 0 && used == 100 && !hasDecrease && tokens > 0
    }

    private func consumption(excludingIdle: Bool) -> Double {
        used - initialUsed - (excludingIdle ? unmatchedPercent : 0)
    }

    func equivalent(excludingIdle: Bool = true) -> Int? {
        let span = consumption(excludingIdle: excludingIdle)
        guard !hasDecrease, span > 0.000001, sampledTokens > baseline else { return nil }
        return Int(exactly: (Double(sampledTokens - baseline) * 100 / span).rounded())
    }

    // Pool observed consumption, not the individual extrapolations. A short
    // period cut off by a reset contributes in proportion to the quota it used.
    static func estimate(_ cycles: [QuotaCycle], excludingIdle: Bool = true) -> Int? {
        let eligible = cycles.filter { $0.equivalent(excludingIdle: excludingIdle) != nil }
        let span = eligible.reduce(0.0) { $0 + $1.consumption(excludingIdle: excludingIdle) }
        guard span > 0 else { return nil }
        let deltas = eligible.reduce(0.0) { $0 + Double($1.sampledTokens - $1.baseline) }
        return Int(exactly: (deltas * 100 / span).rounded())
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

            var current: QuotaCycle?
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
                    if var previous = current {
                        if redemptions[resetIndex] < previous.resetsAt { previous.resetAt = redemptions[resetIndex] }
                        rows.append(previous)
                        current = nil
                    }
                    resetIndex += 1
                }
                // A token-only delta may continue an observed window, never reopen one.
                guard let percent = point.used else {
                    if let deadline = current?.resetsAt, sameDeadline(deadline, point.resetsAt) {
                        current?.append(point)
                    }
                    continue
                }
                if var previous = current,
                   !sameDeadline(previous.resetsAt, point.resetsAt) || (percent == 0 && previous.used > 0)
                    || (previous.used == 100 && percent < 100) {
                    if point.date < previous.resetsAt { previous.resetAt = point.date }
                    rows.append(previous)
                    current = nil
                }
                if current == nil {
                    current = QuotaCycle(first: point, percent: percent)
                } else {
                    current?.append(point)
                }
            }
            if var last = current {
                if resetIndex < redemptions.count, redemptions[resetIndex] < last.resetsAt {
                    last.resetAt = redemptions[resetIndex]
                }
                rows.append(last)
            }
        }
        return rows.sorted {
            if $0.start != $1.start { return $0.start > $1.start }
            return $0.minutes > $1.minutes
        }
    }
}
