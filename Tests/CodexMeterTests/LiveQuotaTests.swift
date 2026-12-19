import Foundation
import Testing
@testable import CodexMeter

struct LiveQuotaTests {
    private let now = Date(timeIntervalSince1970: 2_000_000_000)

    private func response(percent: Double = 1, primary: Bool = true) -> Data {
        Data("""
        {"rate_limit":{"\(primary ? "primary_window" : "secondary_window")":{"used_percent":\(percent),"limit_window_seconds":604800,"reset_at":\(now.timeIntervalSince1970 + 86400)}},"additional_rate_limits":[{"rate_limit":{"primary_window":{"used_percent":99,"limit_window_seconds":604800,"reset_at":2000086400}}}]}
        """.utf8)
    }

    private func auth(_ root: URL, account: String = "synthetic-A") throws {
        let payload = Data(#"{"sub":"synthetic-user"}"#.utf8).base64EncodedString()
        let data = try JSONSerialization.data(withJSONObject: ["auth_mode": "chatgpt", "tokens": [
            "account_id": account, "access_token": "synthetic", "id_token": "header.\(payload).signature"]])
        try data.write(to: root.appendingPathComponent("auth.json"), options: .atomic)
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-3600)], ofItemAtPath: root.appendingPathComponent("auth.json").path)
    }

    @Test func primaryAndSecondaryWeeklyWindowsUseCanonicalQuotaOnly() throws {
        for primary in [true, false] {
            let observation = try LiveQuotaClient.decode(response(primary: primary), sampledAt: now)
            var snapshot = UsageSnapshot.empty
            observation.apply(to: &snapshot, now: now)
            #expect(snapshot.sevenDayRate?.usedPercent == 1)
            #expect(snapshot.mainRateSampledAt == now)
            #expect(snapshot.selectedRateLimitID == "codex")
        }
        for body in [#"{}"#, #"{"rate_limit":null}"#, String(decoding: response(percent: 101), as: UTF8.self)] {
            #expect(throws: LiveQuotaError.self) { try LiveQuotaClient.decode(Data(body.utf8), sampledAt: now) }
        }
    }

    private actor Transport {
        var calls = 0
        var fail = false
        var nextResponseGate: AsyncStream<Void>?
        let body: Data
        init(_ body: Data) { self.body = body }
        func setFailure(_ value: Bool = true) { fail = value }
        func pauseNextResponse(until gate: AsyncStream<Void>) { nextResponseGate = gate }
        func send(_ request: URLRequest) async throws -> (Data, Int) {
            calls += 1
            #expect(request.url?.absoluteString == "https://chatgpt.com/backend-api/wham/usage")
            #expect(request.httpMethod == "GET")
            #expect(request.cachePolicy == .reloadIgnoringLocalCacheData)
            #expect(request.value(forHTTPHeaderField: "ChatGPT-Account-Id") == "synthetic-A")
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer synthetic")
            if let gate = nextResponseGate {
                nextResponseGate = nil
                for await _ in gate { break }
            }
            if fail { throw URLError(.notConnectedToInternet) }
            return (body, 200)
        }
    }

    @MainActor @Test func updatedLocalUsageIsVisibleWhileQuotaResponseIsPending() async throws {
        let root = TestFixtureDirectory.root.appendingPathComponent("slow-quota-" + UUID().uuidString)
        let sessions = root.appendingPathComponent("sessions")
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        try auth(root)
        let defaults = try #require(UserDefaults(suiteName: "CodexMeterTests.SlowQuota." + UUID().uuidString))
        let transport = Transport(response())
        let time = now
        let client = LiveQuotaClient(transport: { try await transport.send($0) }, clock: { time })
        let store = UsageStore(reader: CodexUsageReader(), folderAccess: CodexFolderAccess(defaults: defaults, selectedURL: root),
                               defaults: defaults, effectsEnabled: false, clock: { time }, quotaClient: client)
        await store.refresh(userInitiated: true)
        #expect(store.snapshot.allTime.total == 0)
        #expect(store.snapshot.sevenDayRate?.usedPercent == 1)

        let record = """
        {"timestamp":"\(now.ISO8601Format())","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"total_tokens":250,"input_tokens":200,"output_tokens":50}}}}
        """
        try record.write(to: sessions.appendingPathComponent("synthetic.jsonl"), atomically: true, encoding: .utf8)
        let gate = AsyncStream<Void>.makeStream()
        await transport.pauseNextResponse(until: gate.stream)
        let refresh = Task { await store.refresh(userInitiated: true) }
        let deadline = ContinuousClock.now + .seconds(5)
        while !store.isWaitingForQuota, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(store.isWaitingForQuota)
        #expect(store.isRefreshing)
        #expect(store.snapshot.allTime.total == 250)
        #expect(store.snapshot.sevenDayRate?.usedPercent == 1)
        #expect(store.refreshFeedback == nil)

        gate.continuation.finish()
        await refresh.value
        #expect(!store.isRefreshing)
        #expect(!store.isWaitingForQuota)
        #expect(store.snapshot.allTime.total == 250)
        #expect(store.refreshFeedback?.outcome == .noNewSample)
    }

    @MainActor @Test func manualRefreshFetchesWithoutNewSessionAndOfflineRefreshKeepsNewerQuota() async throws {
        let root = TestFixtureDirectory.root.appendingPathComponent("live-quota-" + UUID().uuidString)
        let sessions = root.appendingPathComponent("sessions")
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        try auth(root)
        // The unchanged local file still says 80% used before an account reset.
        let local = """
        {"timestamp":"\(now.addingTimeInterval(-1800).ISO8601Format())","type":"event_msg","payload":{"type":"token_count","info":null,"rate_limits":{"limit_id":"codex","primary":{"used_percent":80,"window_minutes":10080,"resets_at":2000080000}}}}
        """
        try local.write(to: sessions.appendingPathComponent("synthetic.jsonl"), atomically: true, encoding: .utf8)
        let defaults = try #require(UserDefaults(suiteName: "CodexMeterTests.LiveQuota." + UUID().uuidString))
        let transport = Transport(response())
        let time = now
        let client = LiveQuotaClient(transport: { try await transport.send($0) }, clock: { time })
        let store = UsageStore(folderAccess: CodexFolderAccess(defaults: defaults, selectedURL: root), defaults: defaults,
                               effectsEnabled: false, clock: { time }, quotaClient: client)
        await store.refresh(userInitiated: true)
        #expect(store.snapshot.sevenDayRate?.usedPercent == 1)
        #expect(store.snapshot.mainRateSampledAt == now)
        #expect(store.refreshFeedback?.outcome == .newSample)
        #expect(store.errorMessage == nil)
        #expect(store.snapshot.allTime.total == 0)
        await store.refresh() // No extra query on an incidental refresh inside the polling interval.
        #expect(await transport.calls == 1)
        #expect(store.snapshot.sevenDayRate?.usedPercent == 1)
        await transport.setFailure()
        await store.refresh(userInitiated: true)
        #expect(await transport.calls == 2)
        #expect(store.snapshot.sevenDayRate?.usedPercent == 1)
        #expect(store.snapshot.mainRateSampledAt == now)
        #expect(store.refreshFeedback?.outcome == .incomplete)
        #expect(store.errorMessage?.contains("账户额度服务") == true)
        // A fresh launch must also prefer a newer account sample over the old file.
        let restarted = UsageStore(folderAccess: CodexFolderAccess(defaults: defaults, selectedURL: root), defaults: defaults,
                                   effectsEnabled: false, clock: { time })
        await restarted.refresh()
        #expect(restarted.snapshot.sevenDayRate?.usedPercent == 1)
        #expect(restarted.snapshot.mainRateSampledAt == now)
    }

    @MainActor @Test func accountQuotaPollingRecoversAfterClockMovesBackward() async throws {
        let root = TestFixtureDirectory.root.appendingPathComponent("quota-clock-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("sessions"), withIntermediateDirectories: true)
        try auth(root)
        let defaults = try #require(UserDefaults(suiteName: "CodexMeterTests.QuotaClock." + UUID().uuidString))
        let transport = Transport(response())
        let initialTime = now
        var time = initialTime
        let client = LiveQuotaClient(transport: { try await transport.send($0) }, clock: { initialTime })
        let store = UsageStore(reader: CodexUsageReader(),
            folderAccess: CodexFolderAccess(defaults: defaults, selectedURL: root),
            defaults: defaults, effectsEnabled: false, clock: { time }, quotaClient: client)

        await store.refreshIfNeeded()
        #expect(await transport.calls == 1)
        time = initialTime.addingTimeInterval(-60)
        await store.refreshIfNeeded()
        #expect(await transport.calls == 2)
        time = initialTime.addingTimeInterval(-59)
        await store.refreshIfNeeded()
        #expect(await transport.calls == 2)
    }

    @Test func changedAccountAndRejectedResponsesNeverApplyQuota() async throws {
        let root = TestFixtureDirectory.root.appendingPathComponent("live-quota-account-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try auth(root)
        let source = CodexDataSource(root: root)
        let identity = try #require(CodexCredentials.read(home: root)?.identity)
        let context = CodexDataContext(source: source, accountIdentity: identity, since: now.addingTimeInterval(-3600))
        for status in [401, 429, 500, 302] {
            let client = LiveQuotaClient(transport: { _ in (Data(), status) })
            await #expect(throws: LiveQuotaError.self) { try await client.load(context: context) }
        }
        let body = response()
        let client = LiveQuotaClient(transport: { _ in
            try auth(root, account: "synthetic-B")
            return (body, 200)
        })
        await #expect(throws: LiveQuotaError.self) { try await client.load(context: context) }
    }

    private actor LocalSource: LocalUsageReading {
        nonisolated let calendar = Calendar(identifier: .gregorian)
        var cacheWarning: String? { nil }
        var total: Int?
        var gate: AsyncStream<Void>?
        var calls = 0
        func set(_ total: Int?, gate: AsyncStream<Void>? = nil) { self.total = total; self.gate = gate }
        func loadWithActivity(now: Date, codexHome: URL?, force: Bool, quotaSince: Date,
                              onFileProgress: (@Sendable (Int, Int) async -> Void)?,
                              onActivity: (@Sendable (Int, Int) async -> Void)?,
                              onProgress: (@Sendable (UsageSnapshot, Int, Int) async -> Void)?) async throws -> UsageSnapshot {
            calls += 1
            if let gate { for await _ in gate { break } }
            try Task.checkCancellation()
            var value = UsageSnapshot.empty
            value.today.total = total ?? 999
            value.lastUpdated = now
            await onProgress?(value, 1, 2)
            guard total != nil else { throw CocoaError(.fileReadNoPermission) }
            value.fileCount = 2
            return value
        }
    }

    @MainActor private func isolatedStore(_ reader: LocalSource, transport: Transport,
                                           clock: @escaping () -> Date) throws -> (UsageStore, UserDefaults, URL) {
        let root = TestFixtureDirectory.root.appendingPathComponent("refresh-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try auth(root)
        let defaults = try #require(UserDefaults(suiteName: "CodexMeterTests.Independent." + UUID().uuidString))
        let observedAt = now
        let client = LiveQuotaClient(transport: { try await transport.send($0) }, clock: { observedAt })
        return (UsageStore(reader: reader, folderAccess: CodexFolderAccess(defaults: defaults, selectedURL: root),
                           defaults: defaults, effectsEnabled: false, clock: clock, quotaClient: client), defaults, root)
    }

    @MainActor @Test func shortWindowHistoryIsSeparateFromWeeklyVelocityAndAccountScoped() async throws {
        let data = Data("""
        {"rate_limit":{"primary_window":{"used_percent":70,"limit_window_seconds":28800,"reset_at":2000003600},
                       "secondary_window":{"used_percent":22,"limit_window_seconds":604800,"reset_at":2000086400}}}
        """.utf8)
        let (store, defaults, root) = try isolatedStore(LocalSource(), transport: Transport(data), clock: { now })
        await store.refresh(userInitiated: true)
        let scope = try #require(store.context?.quotaScope)
        #expect(RateHistory.samples(scope: scope, defaults: defaults).map(\.usedPercent) == [22])
        #expect(RateHistory.samples(scope: scope, defaults: defaults, minutes: 480).map(\.usedPercent) == [70])
        #expect(store.cycleSamples().map(\.minutes) == [10_080, 480])
        try auth(root, account: "synthetic-B")
        store.synchronizeContext()
        #expect(store.cycleSamples().isEmpty)
    }

    @MainActor @Test func liveResultSurvivesFailedLocalReadAndDoesNotThrottleRecovery() async throws {
        let reader = LocalSource()
        let transport = Transport(response(percent: 37))
        let (store, defaults, _) = try isolatedStore(reader, transport: transport, clock: { now })
        await store.refresh(userInitiated: true)
        #expect(store.snapshot.today.total == 0)
        #expect(store.snapshot.mainRateSampledAt == now)
        #expect(store.snapshot.sevenDayRate?.usedPercent == 37)
        #expect(store.lastSuccessfulRefresh == nil)
        #expect(store.refreshFeedback?.outcome == .incomplete)
        let scope = try #require(store.context?.quotaScope)
        #expect(RateHistory.samples(scope: scope, defaults: defaults).count == 1)
        var restored = UsageSnapshot.empty
        QuotaRateCache.restore(into: &restored, scope: scope, defaults: defaults, now: now)
        #expect(restored.sevenDayRate?.usedPercent == 37)

        await reader.set(260)
        await store.refreshIfNeeded()
        #expect(store.lastSuccessfulRefresh == now)
        #expect(store.snapshot.today.total == 260)
        #expect(store.snapshot.sevenDayRate?.usedPercent == 37)
        #expect(store.errorMessage == nil)
        #expect(await transport.calls == 1)
        #expect(RateHistory.samples(scope: scope, defaults: defaults).count == 1)
    }

    @MainActor @Test func liveResultIsVisibleWhileFilesAreBlockedAndSurvivesProgress() async throws {
        let reader = LocalSource()
        let gate = AsyncStream<Void>.makeStream()
        await reader.set(410, gate: gate.stream)
        let (store, _, _) = try isolatedStore(reader, transport: Transport(response(percent: 28)), clock: { now })
        let pending = Task { await store.refresh(userInitiated: true) }
        let deadline = ContinuousClock.now + .seconds(3)
        while store.snapshot.sevenDayRate == nil && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(store.snapshot.sevenDayRate?.usedPercent == 28)
        #expect(store.isRefreshing)
        #expect(store.lastSuccessfulRefresh == nil)
        gate.continuation.finish()
        await pending.value
        #expect(store.snapshot.sevenDayRate?.usedPercent == 28)
        #expect(store.snapshot.today.total == 410)
        #expect(store.refreshFeedback?.outcome == .newSample)
    }

    @MainActor @Test func liveQuotaAfterMidnightDoesNotRedatePreviousTokenTotals() async throws {
        let reader = LocalSource()
        await reader.set(70)
        let transport = Transport(response(percent: 57))
        await transport.setFailure()
        let yesterday = now.addingTimeInterval(-86_400)
        var time = yesterday
        let (store, _, root) = try isolatedStore(reader, transport: transport, clock: { time })
        try FileManager.default.setAttributes([.modificationDate: yesterday.addingTimeInterval(-60)],
                                               ofItemAtPath: root.appendingPathComponent("auth.json").path)
        await store.refresh(userInitiated: true)
        #expect(store.snapshot.sevenDayRate == nil)
        #expect(store.widgetUsage.sourceIncomplete == false)
        let day = try #require(store.widgetUsage.tokenDay)
        time = now
        await reader.set(nil)
        await transport.setFailure(false)
        await store.refresh(userInitiated: true)
        let widget = store.widgetUsage
        #expect(store.lastSuccessfulRefresh == yesterday)
        #expect(widget.ratePercent == 57)
        #expect(widget.todayTokens == 70)
        #expect(widget.tokenDay == day)
        #expect(!widget.hasCurrentTokenTotals(at: now, calendar: reader.calendar))
        #expect(widget.sourceIncomplete == true)
        #expect(store.refreshFeedback?.outcome == .incomplete)
    }

    @MainActor @Test func bothFailuresPreserveLastGoodLocalTimeAndDoNotHideEitherError() async throws {
        let reader = LocalSource()
        await reader.set(70)
        let transport = Transport(response(percent: 46))
        var time = now
        let (store, _, _) = try isolatedStore(reader, transport: transport, clock: { time })
        await store.refresh(userInitiated: true)
        let previous = store.snapshot
        time = now.addingTimeInterval(12)
        await reader.set(nil)
        await transport.setFailure()
        await store.refresh(userInitiated: true)
        #expect(store.lastSuccessfulRefresh == now)
        #expect(store.snapshot == previous)
        #expect(store.errorMessage?.contains("读取失败") == true)
        #expect(store.errorMessage?.contains("账户额度服务") == true)
        #expect(store.refreshFeedback?.outcome == .failed)
        await reader.set(88)
        await store.refreshIfNeeded()
        #expect(store.snapshot.today.total == 88)
        #expect(await transport.calls == 2)
    }

    @MainActor @Test func staleQuotaCannotReturnAfterAccountSwitchDuringFailedRead() async throws {
        let reader = LocalSource()
        let transport = Transport(response(percent: 47))
        let gate = AsyncStream<Void>.makeStream()
        await transport.pauseNextResponse(until: gate.stream)
        let (store, defaults, root) = try isolatedStore(reader, transport: transport, clock: { now })
        let pending = Task { await store.refresh(userInitiated: true) }
        let deadline = ContinuousClock.now + .seconds(3)
        while await transport.calls < 1 && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try auth(root, account: "synthetic-B")
        #expect(store.synchronizeContext())
        gate.continuation.finish()
        await pending.value
        let scope = try #require(store.context?.quotaScope)
        #expect(store.snapshot.sevenDayRate == nil)
        #expect(store.snapshot.today.total == 0)
        #expect(store.refreshFeedback == nil)
        #expect(!store.isRefreshing)
        #expect(RateHistory.samples(scope: scope, defaults: defaults).isEmpty)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["CODEX_HEALTH_LIVE_QUOTA_CHECK"] == "1"))
    func authorizedLiveEndpointCheck() async throws {
        let source = CodexDataSource(root: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex"))
        let identity = try #require(CodexCredentials.read(home: source.home)?.identity)
        let context = CodexDataContext(source: source, accountIdentity: identity, since: .distantPast)
        let result = try await LiveQuotaClient().load(context: context)
        let weekly = try #require([result.primary, result.secondary].compactMap { $0 }.first { $0.windowMinutes == 10_080 })
        print("Live quota verified: remaining \(100 - weekly.usedPercent)%, sampled \(result.sampledAt.ISO8601Format())")
    }
}
