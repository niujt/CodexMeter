import Foundation
import Testing
@testable import CodexMeter

struct QuotaCycleUsageTests {
    private let now = Date(timeIntervalSince1970: 1_791_000_000)

    private func line(_ offset: Double, total: Int, reset: Date?, used: Int = 10,
                      model: String = "main", limit: String = "codex", short: (Int, Date, Int)? = nil) throws -> String {
        var payload: [String: Any] = ["type": "token_count", "info": [
            "total_token_usage": ["total_tokens": total, "input_tokens": total]]]
        var limits: [String: Any] = ["limit_id": limit]
        if let reset {
            limits["primary"] = ["used_percent": used, "window_minutes": 10_080, "resets_at": reset.timeIntervalSince1970]
        }
        if let (minutes, end, percent) = short {
            limits["secondary"] = ["used_percent": percent, "window_minutes": minutes, "resets_at": end.timeIntervalSince1970]
        }
        if limits.count > 1 { payload["rate_limits"] = limits }
        let date = ISO8601DateFormatter().string(from: now.addingTimeInterval(offset))
        let context: [String: Any] = ["timestamp": date, "type": "turn_context", "payload": ["model": model]]
        let event: [String: Any] = ["timestamp": date, "type": "event_msg", "payload": payload]
        return try [context, event].map { String(decoding: try JSONSerialization.data(withJSONObject: $0), as: UTF8.self) }.joined(separator: "\n")
    }

    @Test func separatesSameDayResetsAndAccumulatesDeltasAcrossSessionsAndRestart() async throws {
        let root = TestFixtureDirectory.root.appendingPathComponent(UUID().uuidString)
        let sessions = root.appendingPathComponent("sessions")
        let cache = root.appendingPathComponent("cache")
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        let file = sessions.appendingPathComponent("a.jsonl")
        let resetA = now.addingTimeInterval(86_400)
        let resetB = resetA.addingTimeInterval(600)
        let lines = try [line(-600, total: 100, reset: resetA, used: 80),
                         line(-500, total: 150, reset: resetA, used: 90),
                         line(-400, total: 200, reset: resetB, used: 0),
                         line(-300, total: 250, reset: nil)]
        try (lines.joined(separator: "\n") + "\n").write(to: file, atomically: true, encoding: .utf8)
        try line(-200, total: 30, reset: resetB).write(to: sessions.appendingPathComponent("b.jsonl"), atomically: true, encoding: .utf8)
        let reader = CodexUsageReader(cacheDirectory: cache)
        let first = try await reader.load(now: now, codexHome: root)
        #expect(first.rateTimeline.count == 2)
        #expect(first.rateTimeline.first { $0.resetsAt == resetA }?.tokens == 150)
        #expect(first.rateTimeline.first { $0.resetsAt == resetB }?.tokens == 130)
        let cycles = QuotaCycle.history(local: first.quotaCyclePoints, samples: [], resets: [], selectedLimit: "codex", now: now)
        #expect(cycles.map(\.tokens) == [130, 150])
        #expect(cycles.last?.resetAt == now.addingTimeInterval(-400))
        #expect(cycles.last?.equivalent() == 500)
        #expect(QuotaCycle.estimate(cycles) == 900)
        let repeated = try await reader.load(now: now, codexHome: root)
        #expect(repeated == first)
        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        // A session counter reset still contributes its full new delta to the quota cycle.
        try handle.write(contentsOf: Data((line(-100, total: 20, reset: resetB) + "\n").utf8))
        try handle.close()
        let restarted = CodexUsageReader(cacheDirectory: cache)
        let updated = try await restarted.load(now: now, codexHome: root)
        #expect(await restarted.incrementalFileCount == 1)
        #expect(updated.rateTimeline.first { $0.resetsAt == resetA }?.tokens == 150)
        #expect(updated.rateTimeline.first { $0.resetsAt == resetB }?.tokens == 150)
        let forced = try await restarted.load(now: now, codexHome: root, force: true)
        #expect(forced == updated)
    }

    @Test func respectsAccountBoundaryFutureEventsAndSeparateQuotaBuckets() async throws {
        let root = TestFixtureDirectory.root.appendingPathComponent(UUID().uuidString)
        let sessions = root.appendingPathComponent("sessions")
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        let reset = now.addingTimeInterval(86_400)
        let lines = try [line(-600, total: 100, reset: reset),
                         line(-400, total: 140, reset: reset),
                         line(-300, total: 150, reset: reset, model: "codex-spark"),
                         line(-200, total: 170, reset: reset, model: "alternate", limit: "other"),
                         line(100, total: 200, reset: reset)]
        try lines.joined(separator: "\n").write(to: sessions.appendingPathComponent("a.jsonl"), atomically: true, encoding: .utf8)
        let reader = CodexUsageReader()
        let snapshot = try await reader.load(now: now, codexHome: root, quotaSince: now.addingTimeInterval(-500))
        #expect(snapshot.rateTimeline.count == 1)
        #expect(snapshot.rateTimeline.first?.tokens == 40)
        let cycles = QuotaCycle.history(local: snapshot.quotaCyclePoints, samples: [], resets: [], selectedLimit: "codex", now: now)
        #expect(cycles.map(\.tokens) == [40])
        let later = try await reader.load(now: now.addingTimeInterval(100), codexHome: root, quotaSince: now.addingTimeInterval(-500))
        #expect(later.rateTimeline.first?.tokens == 70)
    }

    @Test func weeklyAndShortWindowsShareDeltasButResetIndependently() async throws {
        let root = TestFixtureDirectory.root.appendingPathComponent(UUID().uuidString)
        let sessions = root.appendingPathComponent("sessions")
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        let end = now.addingTimeInterval(3600)
        let next = end.addingTimeInterval(28_800)
        let rows = try [
            line(-900, total: 0, reset: end, used: 0, short: (480, end, 0)),
            line(-800, total: 250, reset: end, used: 20, short: (480, end, 100)),
            line(-700, total: 280, reset: end, used: 25, short: (480, next, 0)),
            line(-600, total: 510, reset: nil),
            line(-500, total: 550, reset: end, used: 60, short: (480, next, 60)),
            line(-400, total: 650, reset: end, used: 90, limit: "skydive", short: (480, next, 90)),
            line(-300, total: 750, reset: nil),
            line(-200, total: 850, reset: end, used: 100, short: (480, next, 100))
        ]
        try rows.joined(separator: "\n").write(to: sessions.appendingPathComponent("a.jsonl"), atomically: true, encoding: .utf8)
        let cache = root.appendingPathComponent("cache")
        let snapshot = try await CodexUsageReader(cacheDirectory: cache).load(now: now, codexHome: root)
        let cycles = QuotaCycle.history(local: snapshot.quotaCyclePoints, samples: [], resets: [], selectedLimit: "codex", now: now)
        let weekly = cycles.filter { $0.minutes == 10_080 }
        let short = cycles.filter { $0.minutes == 480 }
        #expect(weekly.map(\.tokens) == [650])
        #expect(QuotaCycle.estimate(weekly) == 650)
        #expect(short.map(\.tokens) == [400, 250])
        #expect(QuotaCycle.estimate(short) == 325)
        #expect(snapshot.rateTimeline.map(\.tokens) == [650])
        #expect(snapshot.allTime.total == 850)
        let restarted = CodexUsageReader(cacheDirectory: cache)
        #expect(try await restarted.load(now: now, codexHome: root) == snapshot)
        #expect(await restarted.reusedFileCount == 1)
    }

    @Test func shortOnlyWindowAndCounterResetNeverCreateWeeklyHistory() async throws {
        let root = TestFixtureDirectory.root.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let end = now.addingTimeInterval(600)
        let rows = try [line(-500, total: 40, reset: nil, short: (480, end, 0)),
                        line(-400, total: 60, reset: nil, short: (480, end, 40)),
                        line(-300, total: 20, reset: nil, short: (480, end, 100))]
        try rows.joined(separator: "\n").write(to: root.appendingPathComponent("b.jsonl"), atomically: true, encoding: .utf8)
        let snapshot = try await CodexUsageReader().load(now: now, codexHome: root)
        let rowsByCycle = QuotaCycle.history(local: snapshot.quotaCyclePoints, samples: [], resets: [], selectedLimit: nil, now: now)
        #expect(rowsByCycle.map(\.minutes) == [480])
        #expect(rowsByCycle.map(\.tokens) == [80])
        #expect(snapshot.rateTimeline.isEmpty)
    }

    @Test func ignoresFiveHourHistoryFromBothLocalAndLiveSamples() {
        let unsupported = QuotaCyclePoint(date: now, minutes: 300, resetsAt: now.addingTimeInterval(600),
                                          limitID: "codex", used: 20, tokens: 400)
        let cycles = QuotaCycle.history(local: [unsupported, point(-60, 10, 100)], samples: [unsupported],
                                        resets: [], selectedLimit: "codex", now: now)
        #expect(cycles.map(\.minutes) == [10_080])
    }

    @Test func repeatedSecondLevelDeadlineChangesStayInOneWeekBeforeEarlyReset() throws {
        let deadline = now.addingTimeInterval(3600)
        var points = [point(-2000, 0, 0)]
        for index in 0..<420 {
            points.append(.init(date: now.addingTimeInterval(Double(index - 1000)), minutes: 10_080,
                                resetsAt: deadline.addingTimeInterval(index.isMultiple(of: 2) ? -1 : 1),
                                limitID: "codex", used: 55, tokens: 100_000))
        }
        points.append(point(-550, nil, 3_000_000))
        points.append(point(-520, 74, 29_000_000))
        let next = QuotaCyclePoint(date: now, minutes: 10_080, resetsAt: now.addingTimeInterval(604_800),
                                   limitID: "codex", used: 0, tokens: 0)
        let cycles = QuotaCycle.history(local: points, samples: [next], resets: [], selectedLimit: "codex", now: now)
        #expect(cycles.count == 1)
        let old = try #require(cycles.last)
        #expect(old.tokens == 74_000_000)
        #expect(old.resetAt == now)
        #expect(old.equivalent() == 100_000_000)
        #expect(QuotaCycle.estimate(cycles) == 100_000_000)
    }

    private func point(_ offset: Double, _ percent: Double?, _ tokens: Int) -> QuotaCyclePoint {
        .init(date: now.addingTimeInterval(offset), minutes: 10_080, resetsAt: now.addingTimeInterval(3600),
              limitID: "codex", used: percent, tokens: tokens)
    }

    @Test func splitsRedemptionsAndReturnsToFullEvenWhenDeadlineIsUnchanged() {
        let points = [point(-90, 0, 0), point(-80, 50, 200), point(-70, 60, 100),
                      point(-50, 15, 30), point(-40, 45, 120), point(-30, 0, 0),
                      point(-20, 90, 400), point(-15, nil, 40), point(-5, nil, 200)]
        let events = [ResetHistoryEvent(id: "grant", kind: "granted", occurredAt: now.addingTimeInterval(-75)),
                      ResetHistoryEvent(id: "reset", kind: "redeemed", occurredAt: now.addingTimeInterval(-60))]
        let cycles = QuotaCycle.history(local: points.reversed(), samples: [point(-10, 100, 0)],
                                        resets: events, selectedLimit: "codex", now: now)
        #expect(cycles.map(\.tokens) == [440, 150, 300])
        #expect(cycles.map { $0.equivalent() } == [440, 400, 500])
        #expect(cycles.last?.resetAt == events.last?.occurredAt)
        #expect(QuotaCycle.estimate(cycles) == 453)
    }

    @Test func insufficientAndFlatSamplesAreNotExtrapolated() {
        let cases = [
            [point(-20, 42, 1_000), point(-10, 42, 30)],
            [point(-15, 0, 0), point(-10, 100, 0)],
            [point(-10, 100, 100)]
        ]
        for points in cases {
            let cycles = QuotaCycle.history(local: points, samples: [], resets: [], selectedLimit: "codex", now: now)
            #expect(cycles.count == 1)
            #expect(QuotaCycle.estimate(cycles) == nil)
        }
    }

    @Test func floatingFullBalancePollsAreNotUsagePeriods() {
        let polls = (1...4).map { index in
            let date = now.addingTimeInterval(Double(-900 * index))
            return QuotaCyclePoint(date: date, minutes: 10_080, resetsAt: date.addingTimeInterval(604_800),
                                   limitID: "codex", used: 0)
        }
        #expect(QuotaCycle.history(local: [], samples: polls, resets: [], selectedLimit: "codex", now: now).isEmpty)
        let end = now.addingTimeInterval(604_740)
        let first = QuotaCyclePoint(date: now.addingTimeInterval(-60), minutes: 10_080, resetsAt: end,
                                    limitID: "codex", used: 0, tokens: 10)
        let last = QuotaCyclePoint(date: now, minutes: 10_080, resetsAt: end, limitID: "codex", used: 20, tokens: 90)
        let cycles = QuotaCycle.history(local: [first, last], samples: polls, resets: [], selectedLimit: "codex", now: now)
        #expect(cycles.map(\.start) == [first.date])
        #expect(QuotaCycle.estimate(cycles) == 500)
    }

    @Test func usesPeriodEndpointsDespiteIntermediateQuotaCorrectionsAndClockDrift() throws {
        let drift = QuotaCyclePoint(date: now.addingTimeInterval(-18), minutes: 10_080,
                                    resetsAt: now.addingTimeInterval(3750), limitID: "codex", used: 49, tokens: 40)
        let points = [point(-60, 0, 0), point(-40, 51, 500), drift, point(-10, 59, 271)]
        let cycles = QuotaCycle.history(local: points, samples: [], resets: [], selectedLimit: "codex", now: now)
        #expect(cycles.count == 1)
        let cycle = try #require(cycles.first)
        #expect(cycle.tokens == 811)
        #expect(cycle.consumedPercent == 59)
        #expect(cycle.equivalent() == 1_375)
        #expect(QuotaCycle.estimate(cycles) == 1_375)
    }

    @Test func aLateReportFromTheOldWindowDoesNotReopenIt() {
        let end = now.addingTimeInterval(604_780)
        let first = QuotaCyclePoint(date: now.addingTimeInterval(-20), minutes: 10_080, resetsAt: end,
                                    limitID: "codex", used: 0, tokens: 10)
        let last = QuotaCyclePoint(date: now, minutes: 10_080, resetsAt: end, limitID: "codex", used: 20, tokens: 80)
        let points = [point(-100, 0, 0), point(-60, 61, 610), first, point(-10, 62, 10), last]
        let cycles = QuotaCycle.history(local: points, samples: [], resets: [], selectedLimit: "codex", now: now)
        #expect(cycles.map(\.tokens) == [100, 610])
        #expect(cycles.map(\.used) == [20, 61])
    }

    @Test func deadlineDriftAndALateOldBalanceAroundRedemptionDoNotCreateFragments() throws {
        let old = now.addingTimeInterval(4 * 86_400)
        let new = now.addingTimeInterval(7 * 86_400 - 60)
        let boundary = now.addingTimeInterval(-120)
        let reset = ResetHistoryEvent(id: "used", kind: "used", occurredAt: boundary)
        func sample(_ offset: Double, _ deadline: Date, _ used: Double?, _ tokens: Int) -> QuotaCyclePoint {
            .init(date: now.addingTimeInterval(offset), minutes: 10_080, resetsAt: deadline,
                  limitID: "codex", used: used, tokens: tokens)
        }
        let points = [
            sample(-30_000, old, 0, 0),
            sample(-3_600, old, 92, 900),
            sample(-1_300, old.addingTimeInterval(390), 92, 10),
            sample(-900, old, 93, 20),
            sample(-100, old, nil, 4),
            sample(-80, old, 93, 6),
            sample(-75, new, 0, 10),
            sample(-74, old, 92, 10),
            sample(-30, new, 5, 20)
        ]
        let result = QuotaCycle.history(local: points, samples: [], resets: [reset], selectedLimit: "codex", now: now)
        #expect(result.count == 2)
        let prior = try #require(result.last)
        let current = try #require(result.first)
        #expect(prior.tokens == 930)
        #expect(prior.used == 93)
        #expect(prior.resetAt == boundary)
        #expect(current.start == boundary)
        #expect(current.initialUsed == 0)
        #expect(current.tokens == 50)
        #expect(current.equivalent() == 1_000)
        #expect(QuotaCycle.estimate(result) == 1_000)
    }

    @Test func aMovingDeadlineAloneCannotSplitContinuousConsumption() {
        let initial = now.addingTimeInterval(3600)
        let later = initial.addingTimeInterval(1500)
        let earlier = initial.addingTimeInterval(-600)
        let points = [
            point(-1_300, 92, 241_000),
            point(-130, 93, 5_923_500),
            QuotaCyclePoint(date: now.addingTimeInterval(-80), minutes: 10_080, resetsAt: later,
                            limitID: "codex", used: 93, tokens: 187_500),
            QuotaCyclePoint(date: now.addingTimeInterval(-70), minutes: 10_080, resetsAt: earlier,
                            limitID: "codex", used: 94, tokens: 100)
        ]
        let cycles = QuotaCycle.history(local: points, samples: [], resets: [], selectedLimit: "codex", now: now)
        #expect(cycles.map(\.tokens) == [6_352_100])
        #expect(cycles.first?.resetAt == nil)
        #expect(cycles.first?.used == 94)
    }

    @Test func scheduledExpiryStillStartsANewPeriodWithoutARecordedRedemption() {
        let end = now.addingTimeInterval(-300)
        let first = QuotaCyclePoint(date: end.addingTimeInterval(-500), minutes: 10_080,
                                    resetsAt: end, limitID: "codex", used: 0, tokens: 0)
        let second = QuotaCyclePoint(date: end.addingTimeInterval(-1), minutes: 10_080,
                                     resetsAt: end, limitID: "codex", used: 30, tokens: 30)
        let cycles = QuotaCycle.history(local: [first, second, point(-10, 35, 40)], samples: [],
                                        resets: [], selectedLimit: "codex", now: now)
        #expect(cycles.map(\.tokens) == [40, 30])
        #expect(cycles.last?.resetAt == nil)
    }

    @Test func cachedArchiveSegmentsContributeOnceWithoutRestoringLiveQuota() async throws {
        let base = TestFixtureDirectory.root.appendingPathComponent(UUID().uuidString)
        let root = base.appendingPathComponent(".codex")
        let archive = root.appendingPathComponent("archived_sessions")
        let cache = base.appendingPathComponent("cache")
        try FileManager.default.createDirectory(at: archive, withIntermediateDirectories: true)
        let deadline = now.addingTimeInterval(600)
        let header = #"{"type":"session_meta","payload":{"id":"shared","cwd":"/demo"}}"#
        let first = try line(-500, total: 20, reset: deadline, used: 0)
        let last = try line(-200, total: 970, reset: deadline, used: 97)
        let files = ["one", "copy", "two"].map { archive.appendingPathComponent($0 + ".jsonl") }
        for (file, content) in zip(files, [[header, first], [header, first], [header, first, last]]) {
            try content.joined(separator: "\n").write(to: file, atomically: true, encoding: .utf8)
        }
        let cold = try await CodexUsageReader(cacheDirectory: cache).load(now: now, codexHome: root)
        #expect(cold.quotaCyclePoints.map(\.tokens).reduce(0, +) == 970)
        for file in files {
            try FileManager.default.moveItem(at: file, to: base.appendingPathComponent(file.lastPathComponent))
        }
        let reader = CodexUsageReader(cacheDirectory: cache)
        let saved = try await reader.load(now: now, codexHome: root)
        #expect(saved.mainMenuRate == nil)
        #expect(saved.primaryRate == nil)
        let cycles = QuotaCycle.history(local: saved.quotaCyclePoints, samples: [], resets: [], selectedLimit: "codex", now: now)
        #expect(cycles.map(\.tokens) == [970])
        #expect(QuotaCycle.estimate(cycles) == 1_000)
        let scoped = try await reader.load(now: now, codexHome: root, quotaSince: now.addingTimeInterval(-100))
        #expect(scoped.quotaCyclePoints.isEmpty)
        try FileManager.default.moveItem(at: base.appendingPathComponent("two.jsonl"), to: files[2])
        let restored = try await reader.load(now: now, codexHome: root)
        #expect(restored.mainMenuRate?.usedPercent == 97)
        #expect(restored.quotaCyclePoints.map(\.tokens).reduce(0, +) == 970)
    }

    @Test func estimatesAtTwentySixPercentRemainingAndIncludesSmallPartialCycles() {
        let reset = ResetHistoryEvent(id: "reset", kind: "used", occurredAt: now.addingTimeInterval(-35))
        let points = [point(-60, 0, 0), point(-40, 74, 74_000_000),
                      point(-20, 42, 1_000), point(-10, 49, 3_500_000)]
        let cycles = QuotaCycle.history(local: points, samples: [], resets: [reset], selectedLimit: "codex", now: now)
        #expect(cycles.map { $0.equivalent() } == [50_000_000, 100_000_000])
        #expect(cycles.last?.resetAt == reset.occurredAt)
        #expect(QuotaCycle.estimate(cycles) == 95_679_012)
    }

    @Test func threePercentRemainingMeansNinetySevenPercentConsumedEvenAfterIdle() throws {
        let local = [point(-3600, 0, 0), point(-3500, 3, 13_433_800)]
        let cycles = QuotaCycle.history(local: local, samples: [point(-60, 97, 0)],
                                        resets: [], selectedLimit: "codex", now: now)
        let cycle = try #require(cycles.first)
        #expect(cycle.consumedPercent == 97)
        #expect(cycle.equivalent() == 13_849_278)
        #expect(QuotaCycle.estimate(cycles) == 13_849_278)
    }

    @Test func quotaChangesDuringLocalInactivityCountInFull() throws {
        let points = [point(-2000, 0, 0), point(-1800, 30, 30_000_000), point(-1750, 30, 0),
                      point(-80, 74, 24_000_000)]
        let cycles = QuotaCycle.history(local: points, samples: [point(-600, 50, 0)],
                                        resets: [], selectedLimit: "codex", now: now)
        let cycle = try #require(cycles.first)
        #expect(cycle.tokens == 54_000_000)
        #expect(cycle.consumedPercent == 74)
        #expect(cycle.equivalent() == 72_972_973)
        #expect(QuotaCycle.estimate(cycles) == 72_972_973)
    }

    @Test func delayedQuotaChangesAndFlatSamplesKeepLocalTokenDeltas() {
        let points = [point(-2000, 0, 0), point(-1800, 10, 100), point(-1600, 15, 0),
                      point(-1500, nil, 150), point(-1000, 15, 0), point(-600, 25, 0)]
        let cycles = QuotaCycle.history(local: points, samples: [], resets: [], selectedLimit: "codex", now: now)
        #expect(cycles.first?.consumedPercent == 25)
        #expect(QuotaCycle.estimate(cycles) == 1_000)
    }
}
