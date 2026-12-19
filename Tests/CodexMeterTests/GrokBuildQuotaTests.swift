import Foundation
import Testing
@testable import CodexMeter

@MainActor
struct GrokBuildQuotaTests {
    private let payload = """
    {"billingCycleStart":"2026-11-20T00:00:00Z","billingCycleEnd":"2026-12-20T00:00:00.000Z",
     "individualUsage":{"plan":{"autoPercentUsed":24,"apiPercentUsed":91,"totalPercentUsed":67}}}
    """
    private let now = Date(timeIntervalSince1970: 1797120000)

    @Test func firstPartyPoolAndReset() throws {
        let quota = try GrokBuildQuota.decode(Data(payload.utf8), now: now)
        #expect(quota.used == 24)
        #expect(quota.reset == (try Date("2026-12-20T00:00:00Z", strategy: .iso8601)))
        for date in [quota.reset, Date.distantPast] {
            #expect(throws: (any Error).self) { try GrokBuildQuota.decode(Data(payload.utf8), now: date) }
        }
        for invalid in ["\"autoPercentUsed\":101", "\"other\":24", "\"autoPercentUsed\":-1"] {
            let bad = payload.replacingOccurrences(of: "\"autoPercentUsed\":24", with: invalid)
            #expect(throws: (any Error).self) { try GrokBuildQuota.decode(Data(bad.utf8), now: now) }
        }
    }

    @Test func switchingDoesNotMixAccountsOrWidgets() async throws {
        let defaults = try #require(UserDefaults(suiteName: "CodexMeterTests.Source." + UUID().uuidString))
        let store = UsageStore(defaults: defaults, effectsEnabled: false, clock: { now })
        #expect(!store.usesGrok)
        let quota = try GrokBuildQuota.decode(Data(payload.utf8), now: now)
        store.grokLoader = { quota }
        store.selectGrok(true)
        #expect(UsageStore(defaults: defaults, effectsEnabled: false).usesGrok)
        await store.refresh()
        let widget = store.widgetUsage
        #expect(widget.isGrokBuild == true)
        #expect(widget.contextID == nil && widget.todayTokens == 0)
        #expect(widget.quotaSample(at: now).remaining == 76)
        #expect(widget.quotaSample(at: quota.reset).recordedRemaining == nil)
        store.grokLoader = { throw GrokBuildClient.Failure.signIn }
        await store.refresh(userInitiated: true)
        #expect(store.grokMessage?.contains("登录") == true)
        #expect(store.widgetUsage.ratePercent == nil)
        store.selectGrok(false)
        #expect(store.widgetUsage.isGrokBuild == nil)
        #expect(store.grokMessage == nil)
    }

    @Test func switchDuringRefreshDropsLateResult() async throws {
        let defaults = try #require(UserDefaults(suiteName: "CodexMeterTests.Source." + UUID().uuidString))
        let store = UsageStore(defaults: defaults, effectsEnabled: false)
        store.selectGrok(true)
        store.grokLoader = { [weak store] in
            store?.selectGrok(false)
            return try GrokBuildQuota.decode(Data(payload.utf8), now: now)
        }
        await store.refresh()
        #expect(!store.usesGrok && !store.grokLoading)
        #expect(store.grokSample(at: now).recordedPercent == nil)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["CHECK_CURSOR_SIGN_IN"] == "1"))
    func freshWebSessionRequiresLogin() async {
        let client = GrokBuildClient(ephemeral: true)
        do {
            _ = try await client.load()
            Issue.record("Unexpected authenticated response")
        } catch GrokBuildClient.Failure.signIn {
            return
        } catch { Issue.record("Expected the sign-in state") }
    }
}
