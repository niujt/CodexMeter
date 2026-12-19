import SwiftUI
import Testing
@testable import CodexMeter

struct SkydiveQuotaTests {
    private let now = Date(timeIntervalSince1970: 2_000_000_000)
    private let week = #"{"used_percent":42,"limit_window_seconds":604800,"reset_at":2000086400}"#
    private let short = #"{"used_percent":15,"limit_window_seconds":18000,"reset_at":2000003600}"#

    private func snapshot(plan: String, additional: String = "[]") throws -> UsageSnapshot {
        let data = Data("""
        {"plan_type":"\(plan)","rate_limit":{"primary_window":\(short),"secondary_window":\(week)},
         "additional_rate_limits":\(additional)}
        """.utf8)
        var result = UsageSnapshot.empty
        try LiveQuotaClient.decode(data, sampledAt: now).apply(to: &result, now: now)
        return result
    }

    @Test func sharedPlansUseBothAccountWindowsOnlyOnce() throws {
        for plan in ["pro", "prolite", "promax", "business_premium"] {
            let result = try snapshot(plan: plan)
            let quota = try #require(result.skydiveQuota)
            #expect(quota.kind == .shared)
            #expect(quota.fiveHour == result.primaryRate)
            #expect(quota.weekly == result.sevenDayRate)
            #expect(result.sevenDayRate?.usedPercent == 42)
            #expect(result.rateTimeline.isEmpty)
        }
        #expect(try snapshot(plan: "unknown").skydiveQuota == nil)
        #expect(try snapshot(plan: "business").skydiveQuota?.kind == .unspecifiedSeat)
        #expect(try snapshot(plan: "business").skydiveQuota?.weekly == nil)
    }

    @Test func independentLimitIsIdentifiedByNameAndNeverByArrayPosition() throws {
        for field in ["limit_name", "metered_feature"] {
            let result = try snapshot(plan: "plus", additional: """
            [null,{"rate_limit":"bad"},{"limit_name":"notSkydive","rate_limit":{"primary_window":\(week)}},
             {"\(field)":"Codex-Skydive","rate_limit":{"primary_window":
              {"used_percent":75,"limit_window_seconds":604800,"reset_at":2000020000}}}]
            """)
            let quota = try #require(result.skydiveQuota)
            #expect(quota.kind == .independent)
            #expect(quota.weekly?.usedPercent == 75)
            #expect(quota.weekly?.resetsAt == Date(timeIntervalSince1970: 2_000_020_000))
            #expect(quota.fiveHour == nil)
            #expect(result.sevenDayRate?.usedPercent == 42)
            #expect(result.primaryRate?.usedPercent == 15)
        }
    }

    @Test func independentOnlyResponsePreservesExistingCodexWindows() throws {
        var result = try snapshot(plan: "plus")
        let data = Data("""
        {"additional_rate_limits":[{"metered_feature":"skydive","rate_limit":{"primary_window":\(week)}}]}
        """.utf8)
        let later = now.addingTimeInterval(10)
        try LiveQuotaClient.decode(data, sampledAt: later).apply(to: &result, now: later)
        #expect(result.primaryRate?.usedPercent == 15)
        #expect(result.mainRateSampledAt == now)
        #expect(result.skydiveQuota?.sampledAt == later)
        #expect(result.skydiveQuota?.weekly?.usedPercent == 42)
    }

    @Test func noTrialBalanceIsInferredFromTheMainQuota() throws {
        for extra in ["[]", "{}", "[{\"limit_name\":\"spark\",\"rate_limit\":{\"primary_window\":\(week)}}]",
                      #"[{"limit_name":"Skydive","rate_limit":{"primary_window":{"used_percent":200,"limit_window_seconds":604800,"reset_at":2000086400}}}]"#,
                      #"[{"limit_name":"Skydive","rate_limit":{"primary_window":{"used_percent":40,"limit_window_seconds":604800,"reset_at":1999999999}}}]"#] {
            let result = try snapshot(plan: "plus", additional: extra)
            #expect(result.skydiveQuota?.kind == .independent)
            #expect(result.skydiveQuota?.weekly == nil)
            #expect(result.skydiveQuota?.fiveHour == nil)
            #expect(result.sevenDayRate?.usedPercent == 42)
        }
    }

    @Test func localSkydiveNeverBecomesCodexOrChangesItsHistory() async throws {
        let root = TestFixtureDirectory.root.appendingPathComponent(UUID().uuidString)
        let sessions = root.appendingPathComponent("sessions")
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        func record(_ id: String, _ percent: Int, _ offset: Double) -> String {
            """
            {"timestamp":"\(now.addingTimeInterval(offset).ISO8601Format())","type":"event_msg","payload":{"type":"token_count","info":null,"rate_limits":{"limit_id":"\(id)","plan_type":"plus","primary":{"used_percent":\(percent),"window_minutes":10080,"resets_at":2000000100}}}}
            """
        }
        let file = sessions.appendingPathComponent("rollout.jsonl")
        let independent = record("skydive", 23, -5)
        try independent.write(to: file, atomically: true, encoding: .utf8)
        let reader = CodexUsageReader()
        let first = try await reader.load(now: now, codexHome: root)
        #expect(first.skydiveQuota?.weekly?.usedPercent == 23)
        #expect(first.sevenDayRate == nil)
        #expect(first.primaryRate == nil)
        #expect(first.rateTimeline.isEmpty)
        let filtered = try await reader.load(now: now, codexHome: root, quotaSince: now)
        #expect(filtered.skydiveQuota == nil)
        try (independent + "\n" + record("codex", 64, -2)).write(to: file, atomically: true, encoding: .utf8)
        let both = try await reader.load(now: now, codexHome: root)
        #expect(both.sevenDayRate?.usedPercent == 64)
        #expect(both.skydiveQuota?.weekly?.usedPercent == 23)
        #expect(both.rateTimeline.map(\.usedPercent) == [64])
    }

    @Test func cacheHonorsIdentitySamplingTimeAndReset() throws {
        let defaults = try #require(UserDefaults(suiteName: "CodexMeterTests.Skydive." + UUID().uuidString))
        let scope = QuotaScope(id: "test-A", since: now)
        let source = try snapshot(plan: "pro")
        QuotaRateCache.save(source, scope: scope, defaults: defaults, now: now)
        var result = UsageSnapshot.empty
        QuotaRateCache.restore(into: &result, scope: .init(id: "test-B", since: now), defaults: defaults, now: now)
        #expect(result.skydiveQuota == nil)
        QuotaRateCache.restore(into: &result, scope: .init(id: scope.id, since: now.addingTimeInterval(1)),
                               defaults: defaults, now: now.addingTimeInterval(2))
        #expect(result.skydiveQuota == nil)
        QuotaRateCache.restoreMissing(into: &result, scope: scope, defaults: defaults, now: now.addingTimeInterval(3600))
        let quota = try #require(result.skydiveQuota)
        #expect(quota.sampledAt == now)
        #expect(quota.weekly?.usedPercent == 42)
        let sample = QuotaSampleState(percent: quota.fiveHour?.usedPercent, sampledAt: quota.sampledAt,
                                      resetsAt: quota.fiveHour?.resetsAt, now: now.addingTimeInterval(3600))
        #expect(sample.recordedRemaining == nil)
    }
}

@MainActor
struct SkydiveQuotaAppearanceTests {
    @Test func quotaFitsMenuWidth() throws {
        _ = NSApplication.shared
        let time = Date.now.addingTimeInterval(-1200)
        let short = RateWindow(usedPercent: 0, windowMinutes: 300, resetsAt: time.addingTimeInterval(10800))
        let weekly = RateWindow(usedPercent: 75, windowMinutes: 10080, resetsAt: time.addingTimeInterval(540000))
        let view = VStack(alignment: .leading, spacing: 12) {
            SkydiveQuotaView(quota: .init(kind: .shared, sampledAt: time, windows: [short, weekly]))
            Divider()
            SkydiveQuotaView(quota: .init(kind: .independent, sampledAt: .now, windows: [weekly]))
            Divider()
            SkydiveQuotaView(quota: .init(kind: .independent, sampledAt: .now, windows: []))
        }
        .padding(16).frame(width: 320)
        .environment(\.locale, Locale(identifier: "zh_CN"))
        .background(Color(nsColor: .windowBackgroundColor))
        let host = NSHostingView(rootView: view)
        host.appearance = NSAppearance(named: .aqua)
        host.setFrameSize(host.fittingSize)
        let window = NSWindow(contentRect: host.bounds, styleMask: [.borderless], backing: .buffered, defer: true)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        #expect(host.bounds.width == 320)
        #expect((140...245).contains(host.bounds.height))
        if let path = ProcessInfo.processInfo.environment["CODEX_HEALTH_PREVIEW_DIR"] {
            let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            try #require(bitmap.representation(using: .png, properties: [:]))
                .write(to: URL(fileURLWithPath: path).appendingPathComponent("skydive.png"))
        }
    }
}
