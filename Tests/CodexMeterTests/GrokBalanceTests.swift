import Foundation
import Testing
@testable import CodexMeter

struct GrokBalanceTests {
    private static let teamID = "aaaaaaaa-aaaa-4aaa-baaa-aaaaaaaaaaaa"
    private static let key = "synthetic.management-token"
    private let now = Date(timeIntervalSince1970: 1_793_424_000)

    private static func payload(_ cents: String) -> Data {
        Data(#"{"total":{"val":"\#(cents)"}}"#.utf8)
    }

    @Test func sendsOnlyTheTeamBalanceGETAndConvertsPurchasedCents() async throws {
        let client = GrokBalanceClient(transport: { request in
            #expect(request.httpMethod == "GET")
            #expect(request.httpBody == nil)
            #expect(request.url?.absoluteString == "https://management-api.x.ai/v1/billing/teams/\(Self.teamID)/prepaid/balance")
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer \(Self.key)")
            #expect(request.value(forHTTPHeaderField: "Accept") == "application/json")
            #expect(request.cachePolicy == .reloadIgnoringLocalCacheData)
            return (Self.payload("-1000"), 200)
        })
        let snapshot = try await client.load(teamID: Self.teamID.uppercased(), key: Self.key, now: now)
        #expect(snapshot == GrokBalanceSnapshot(balanceUSD: 10, checkedAt: now))
    }

    @Test func spendingCanProduceANegativeBalanceAndZeroMustBeExplicit() throws {
        let spent = try GrokBalanceClient.decode(Self.payload("123"), checkedAt: now)
        #expect(spent.balanceUSD == Decimal(-123) / 100)
        let empty = try GrokBalanceClient.decode(Self.payload("0"), checkedAt: now)
        #expect(empty.balanceUSD == 0)
    }

    @Test func rejectsMalformedBalancesInsteadOfInventingZero() {
        let invalid = ["NaN", "Infinity", "", "1cent", " 1", "1 ", "1e3", "--2", "1,000",
                       "123456789012345678901234567890123456789"].map(Self.payload)
            + [Data("{}".utf8), Data(#"{"total":{"val":1000}}"#.utf8), Data(#"{"total":{}}"#.utf8)]
        for data in invalid {
            #expect(throws: GrokBalanceError.invalidResponse) {
                try GrokBalanceClient.decode(data, checkedAt: now)
            }
        }
    }

    @Test func validatesTeamAndCredentialBeforeTransport() async {
        let client = GrokBalanceClient(transport: { _ in
            Issue.record("Invalid account details must never reach transport")
            return (Self.payload("-1000"), 200)
        })
        for team in ["", "unknown", Self.teamID + "/extra", Self.teamID + "?other=1"] {
            await #expect(throws: GrokBalanceError.invalidTeamID) {
                try await client.load(teamID: team, key: Self.key)
            }
        }
        await #expect(throws: GrokBalanceError.invalidKey) {
            try await client.load(teamID: Self.teamID, key: "bad\nkey")
        }
    }

    @Test func redirectDelegateNeverFollowsTheProposedRequest() async throws {
        let request = try GrokBalanceClient.request(teamID: Self.teamID, key: Self.key)
        let url = try #require(request.url)
        let response = try #require(HTTPURLResponse(url: url, statusCode: 307, httpVersion: nil, headerFields: nil))
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let suspended = session.dataTask(with: request)
        let redirected: URLRequest? = await withCheckedContinuation { continuation in
            GrokBalanceSessionDelegate().urlSession(session, task: suspended, willPerformHTTPRedirection: response,
                                                    newRequest: URLRequest(url: URL(string: "https://example.invalid/")!)) {
                continuation.resume(returning: $0)
            }
        }
        #expect(redirected == nil)
    }

    @Test(arguments: [302, 401, 403, 429, 500])
    func rejectedResponsesNeverExposeTheBody(_ status: Int) async {
        let client = GrokBalanceClient(transport: { _ in (Data(Self.key.utf8), status) })
        await #expect(throws: GrokBalanceError.rejected(status)) {
            try await client.load(teamID: Self.teamID, key: Self.key)
        }
        #expect(!GrokBalanceError.rejected(status).localizedDescription.contains(Self.key))
    }

    private actor Server {
        var calls = 0
        func send() throws -> (Data, Int) {
            calls += 1
            if calls == 3 { throw NSError(domain: GrokBalanceTests.key, code: 1) }
            return (GrokBalanceTests.payload("-\(calls)00"), 200)
        }
    }

    @MainActor @Test func cachesForFiveMinutesAndRetainsTheDatedBalanceOnFailure() async {
        let server = Server()
        let client = GrokBalanceClient(transport: { _ in try await server.send() })
        let store = GrokBalanceStore(teamID: Self.teamID, client: client, readKey: { Self.key })
        await store.refresh(now: now)
        await store.refresh(now: now.addingTimeInterval(299))
        #expect(await server.calls == 1)
        #expect(store.hasCredential)
        let expiry = now.addingTimeInterval(300)
        await store.refresh(now: expiry)
        #expect(store.snapshot?.balanceUSD == 2)
        await store.refresh(force: true, now: expiry.addingTimeInterval(1))
        #expect(await server.calls == 3)
        #expect(store.snapshot == GrokBalanceSnapshot(balanceUSD: 2, checkedAt: expiry))
        #expect(store.errorMessage == GrokBalanceError.unavailable.localizedDescription)
        #expect(!store.isRefreshing)
        store.invalidate()
        #expect(store.snapshot == nil)
        #expect(store.errorMessage == nil)
        #expect(!store.hasCredential)
    }

    @MainActor private final class KeyBox { var key: String? = GrokBalanceTests.key }

    @MainActor @Test func credentialChangeInvalidatesCacheEvenInsideFiveMinutes() async {
        let box = KeyBox()
        let client = GrokBalanceClient(transport: { request in
            let old = request.value(forHTTPHeaderField: "Authorization") == "Bearer \(Self.key)"
            return old ? (Self.payload("-1000"), 200) : (Data(), 403)
        })
        let store = GrokBalanceStore(teamID: Self.teamID, client: client, readKey: { box.key })
        await store.refresh(now: now)
        #expect(store.snapshot?.balanceUSD == 10)
        box.key = "another.synthetic-key"
        await store.refresh(now: now)
        #expect(store.snapshot == nil)
        #expect(store.errorMessage == GrokBalanceError.rejected(403).localizedDescription)
        box.key = nil
        await store.refresh(now: now)
        #expect(!store.hasCredential)
        #expect(store.errorMessage == nil)
    }

    private actor DelayedServer {
        var cancelled = false
        private var release: CheckedContinuation<Void, Never>?
        private var waiter: CheckedContinuation<Void, Never>?

        func waitForFirstRequest() async {
            if release == nil { await withCheckedContinuation { waiter = $0 } }
        }

        func send() async -> (Data, Int) {
            if release != nil { return (GrokBalanceTests.payload("-200"), 200) }
            await withCheckedContinuation { continuation in
                release = continuation
                waiter?.resume()
                waiter = nil
            }
            cancelled = Task.isCancelled
            return (GrokBalanceTests.payload("-100"), 200)
        }

        func finishFirstRequest() {
            release?.resume()
            release = nil
        }
    }

    @MainActor @Test func invalidationCancelsTheRequestAndDiscardsLateResults() async {
        let server = DelayedServer()
        let client = GrokBalanceClient(transport: { _ in await server.send() })
        let store = GrokBalanceStore(teamID: Self.teamID, client: client, readKey: { Self.key })
        let first = Task { await store.refresh(now: now) }
        await server.waitForFirstRequest()
        #expect(store.isRefreshing)
        store.invalidate()
        #expect(!store.isRefreshing)
        await store.refresh(now: now)
        await server.finishFirstRequest()
        await first.value
        #expect(await server.cancelled)
        #expect(store.snapshot?.balanceUSD == 2)
        #expect(!store.isRefreshing)
        #expect(store.errorMessage == nil)
    }
}
