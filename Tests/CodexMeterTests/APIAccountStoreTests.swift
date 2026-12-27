import Foundation
import Testing
@testable import CodexMeter

@MainActor
struct APIAccountStoreTests {
    /// Keep every credential operation in memory and every HTTP request on the mock transport.
    @MainActor
    final class Fixture {
        let defaults: UserDefaults
        var keys: [String: String] = [:]
        var denyRead = false
        var denyWrite = false
        var denyRemove = false
        var writes = 0

        init() throws {
            defaults = try #require(UserDefaults(suiteName: "CodexMeterTests.Accounts." + UUID().uuidString))
        }

        func store() -> APIAccountStore {
            let credentials = APIAccountCredentials(read: { slot in
                if self.denyRead { throw APIBillingError.keychain(-1) }
                return self.keys[slot.account]
            }, write: { slot, value in
                if self.denyWrite { throw APIBillingError.keychain(-1) }
                self.keys[slot.account] = value
                self.writes += 1
            }, remove: { slot in
                if self.denyRemove { throw APIBillingError.keychain(-1) }
                self.keys[slot.account] = nil
            })
            return APIAccountStore(defaults: defaults, credentials: credentials) { account, credentials in
                let read = { try credentials.read(account.keychain) }
                let write: (String) throws -> Void = { try credentials.write(account.keychain, $0) }
                switch account.provider {
                case .openAI:
                    return .openAI(APIBillingStore(client: OpenAIBillingClient(transport: Self.respond),
                                                   readKey: read, writeKey: write))
                case .deepSeek:
                    return .deepSeek(DeepSeekBalanceStore(client: DeepSeekBalanceClient(transport: Self.respond),
                                                         readKey: read, writeKey: write))
                }
            }
        }

        nonisolated static func respond(_ request: URLRequest) async throws -> (Data, Int) {
            guard let authorization = request.value(forHTTPHeaderField: "Authorization"),
                  !authorization.hasSuffix("-rejected") else { return (Data(), 401) }
            let body: String
            switch request.url?.path {
            case "/v1/organization/costs", "/v1/organization/usage/completions":
                body = #"{"data":[],"has_more":false,"next_page":null}"#
            case "/v1/organization/spend_limit":
                body = #"{"threshold_amount":5000,"interval":"month","currency":"USD","enforcement":{"status":"enforcing"}}"#
            case "/user/balance":
                body = #"{"is_available":true,"balance_infos":[{"currency":"CNY","total_balance":"75","granted_balance":"5","topped_up_balance":"70"}]}"#
            default: throw URLError(.badURL)
            }
            return (Data(body.utf8), 200)
        }
    }

    @Test func existingCredentialsAreAdoptedOnceAndKeepTheirSlots() throws {
        let fixture = try Fixture()
        let original = ["organization-admin-key": "sk-synthetic-old-admin", "user-api-key": "sk-synthetic-old-user"]
        fixture.keys = original
        let store = fixture.store()
        store.prepare()
        store.prepare()
        #expect(store.accounts.map(\.provider) == [.openAI, .deepSeek])
        #expect(store.accounts.allSatisfy { $0.usesOriginalSlot })
        #expect(store.menuAccounts == store.accounts)
        let restarted = fixture.store()
        restarted.prepare()
        #expect(restarted.accounts == store.accounts)
        #expect(fixture.writes == 0)
        #expect(fixture.keys == original)

        let legacy = try #require(restarted.accounts.first)
        let deepSeek = try #require(restarted.accounts.first { $0.provider == .deepSeek })
        let extra = try restarted.bind(provider: .openAI, name: "Extra", text: "sk-synthetic-extra-admin")
        let updated = try restarted.bind(provider: .openAI, name: "Updated", text: "sk-synthetic-new-admin",
                                         replacing: legacy.id)
        #expect(updated.id == legacy.id)
        #expect(updated.usesOriginalSlot)
        #expect(fixture.keys["organization-admin-key"] == "sk-synthetic-new-admin")
        try restarted.unbind(updated.id)
        let next = fixture.store()
        next.prepare()
        #expect(next.menuAccounts == [extra, deepSeek])
        #expect(fixture.keys["organization-admin-key"] == nil)
        #expect(fixture.keys[extra.keychain.account] == "sk-synthetic-extra-admin")
        #expect(fixture.keys["user-api-key"] == original["user-api-key"])
    }

    @Test func retiredProviderDoesNotBlockExistingAccounts() throws {
        let fixture = try Fixture()
        let id = UUID(), retired = UUID()
        let data = """
        {"accounts":[{"provider":"grok","id":"\(retired)","name":"Old","usesOriginalSlot":false},
        {"provider":"deepseek","id":"\(id)","name":"Active","usesOriginalSlot":false}],
        "recent":["\(retired)","\(id)"]}
        """
        fixture.defaults.set(Data(data.utf8), forKey: APIAccountStore.indexKey)
        let store = fixture.store()
        store.prepare()
        #expect(store.loadError == nil)
        #expect(store.menuAccounts.map(\.id) == [id])
        #expect(store.sessions[retired] == nil)
        #expect(fixture.writes == 0)
    }

    @Test func providersKeepIndependentRecencyWhileDashboardOrderAndRefreshStayStable() async throws {
        let fixture = try Fixture()
        let store = fixture.store()
        var first: [APIAccount] = [], second: [APIAccount] = []
        for provider in APIKeychain.Provider.allCases {
            first.append(try store.bind(provider: provider, name: "A",
                                        text: "sk-synthetic-\(provider.rawValue)-first"))
            second.append(try store.bind(provider: provider, name: "B",
                                         text: "sk-synthetic-\(provider.rawValue)-second"))
        }
        let stable = store.accounts
        #expect(stable.count == 4)
        #expect(store.sessions.count == 4)
        #expect(store.menuAccounts == second)
        store.activate(first[0].id)
        #expect(store.menuAccounts == [first[0], second[1]])
        store.activate(first[1].id)
        let selected = [first[0], first[1]]
        #expect(store.menuAccounts == selected)
        #expect(store.accounts == stable)

        let restarted = fixture.store()
        restarted.prepare()
        #expect(restarted.menuAccounts == selected)
        let index = try #require(fixture.defaults.data(forKey: APIAccountStore.indexKey))
        for value in fixture.keys.values {
            #expect(!String(decoding: index, as: UTF8.self).contains(value))
        }
        await restarted.refreshMenu()
        for account in stable {
            let session = try #require(restarted.sessions[account.id])
            let expected = selected.contains(account)
            switch session {
            case .openAI(let billing): #expect((billing.snapshot != nil) == expected)
            case .deepSeek(let deepSeek): #expect((deepSeek.snapshot?.balances.first?.total == 75) == expected)
            }
        }
        await restarted.refreshAccounts(stable.filter { $0.provider == .deepSeek }, force: true)
        for account in second {
            let session = try #require(restarted.sessions[account.id])
            switch session {
            case .openAI(let billing): #expect(billing.snapshot == nil)
            case .deepSeek(let deepSeek): #expect(deepSeek.snapshot?.balances.first?.total == 75)
            }
        }
        await restarted.refreshAccounts(stable, force: true)
        for account in stable {
            let session = try #require(restarted.sessions[account.id])
            switch session {
            case .openAI(let billing): #expect(billing.snapshot != nil)
            case .deepSeek(let deepSeek): #expect(deepSeek.snapshot?.balances.first?.total == 75)
            }
        }
        #expect(restarted.menuAccounts == selected)
        #expect(restarted.accounts == stable)
        #expect(fixture.defaults.data(forKey: APIAccountStore.indexKey) == index)
    }

    @Test func unbindingFallsBackToLastViewedAccountAndKeepsOtherProviders() throws {
        let fixture = try Fixture()
        let store = fixture.store()
        let a = try store.bind(provider: .deepSeek, name: "A", text: "sk-synthetic-first")
        let b = try store.bind(provider: .deepSeek, name: "B", text: "sk-synthetic-second")
        let c = try store.bind(provider: .deepSeek, name: "C", text: "sk-synthetic-third")
        let admin = try store.bind(provider: .openAI, name: "A", text: "sk-synthetic-bearer")
        store.activate(b.id)
        store.activate(a.id)
        try store.unbind(a.id)
        #expect(store.sessions[a.id] == nil)
        #expect(store.menuAccounts == [admin, b])
        let restarted = fixture.store()
        restarted.prepare()
        #expect(restarted.menuAccounts == [admin, b])
        try restarted.unbind(b.id)
        #expect(restarted.menuAccounts == [admin, c])
        try restarted.unbind(c.id)
        #expect(restarted.menuAccounts == [admin])
    }

    @Test func duplicateOrInvalidInputNeverMutatesCredentialsOrSettings() throws {
        let fixture = try Fixture()
        let store = fixture.store()
        let key = "sk-synthetic-bearer"
        let original = try store.bind(provider: .deepSeek, name: "Team", text: key)
        let index = fixture.defaults.data(forKey: APIAccountStore.indexKey)
        #expect(throws: APIAccountError.duplicateName) {
            try store.bind(provider: .deepSeek, name: " team ", text: "sk-synthetic-other")
        }
        #expect(throws: APIAccountError.duplicateKey) {
            try store.bind(provider: .deepSeek, name: "Other", text: key)
        }
        #expect(throws: APIAccountError.invalidName) {
            try store.bind(provider: .deepSeek, name: key, text: key)
        }
        #expect(throws: APIAccountError.invalidKey) {
            try store.bind(provider: .openAI, name: "Other", text: "invalid")
        }
        #expect(fixture.writes == 1)
        #expect(store.accounts == [original])
        #expect(fixture.defaults.data(forKey: APIAccountStore.indexKey) == index)
    }

    @Test func cannotReuseABoundCredentialWithAnotherProvider() throws {
        let fixture = try Fixture()
        let store = fixture.store()
        let key = "sk-synthetic-bound-admin"
        let account = try store.bind(provider: .openAI, name: "First", text: key)
        #expect(throws: APIAccountError.duplicateKey) {
            try store.bind(provider: .deepSeek, name: "First", text: key)
        }
        #expect(store.accounts == [account])
        #expect(fixture.writes == 1)
    }

    @Test func keychainFailuresLeaveLastGoodBindingAndSelectionIntact() throws {
        let fixture = try Fixture()
        let store = fixture.store()
        fixture.denyRead = true
        #expect(throws: APIAccountError.unavailable) {
            try store.bind(provider: .openAI, name: "A", text: "sk-synthetic-first")
        }
        #expect(fixture.writes == 0)
        fixture.denyRead = false
        let original = try store.bind(provider: .openAI, name: "A", text: "sk-synthetic-first")
        let index = fixture.defaults.data(forKey: APIAccountStore.indexKey)
        fixture.denyWrite = true
        #expect(throws: APIAccountError.unavailable) {
            try store.bind(provider: .openAI, name: "B", text: "sk-synthetic-second", replacing: original.id)
        }
        fixture.denyRemove = true
        #expect(throws: APIAccountError.unavailable) { try store.unbind(original.id) }
        #expect(store.menuAccounts == [original])
        #expect(store.sessions[original.id] != nil)
        #expect(fixture.keys[original.keychain.account] == "sk-synthetic-first")
        #expect(fixture.defaults.data(forKey: APIAccountStore.indexKey) == index)
    }

    @Test func corruptIndexesAreNotOverwrittenByMigrationOrBinding() throws {
        struct Index: Encodable { let accounts: [APIAccount]; let recent: [UUID] = [] }
        let a = APIAccount(id: UUID(), provider: .openAI, name: "A", usesOriginalSlot: true)
        let b = APIAccount(id: UUID(), provider: .openAI, name: "B", usesOriginalSlot: true)
        let invalid: [Any] = ["wrong type", Data("{".utf8),
                              try JSONEncoder().encode(Index(accounts: [a, a])),
                              try JSONEncoder().encode(Index(accounts: [a, b]))]
        for value in invalid {
            let fixture = try Fixture()
            fixture.keys["user-api-key"] = "sk-synthetic-old-user"
            fixture.defaults.set(value, forKey: APIAccountStore.indexKey)
            let store = fixture.store()
            store.prepare()
            #expect(store.loadError == .corruptIndex)
            #expect(store.sessions.isEmpty)
            #expect(throws: APIAccountError.corruptIndex) {
                try store.bind(provider: .openAI, name: "New", text: "sk-synthetic-second")
            }
            #expect(fixture.writes == 0)
            let current = try #require(fixture.defaults.object(forKey: APIAccountStore.indexKey) as? NSObject)
            #expect(current.isEqual(value))
        }
    }

    @Test func rejectedAccountCannotReplaceAnotherAccountsBalanceOrError() async throws {
        let fixture = try Fixture()
        let store = fixture.store()
        let a = try store.bind(provider: .deepSeek, name: "A", text: "sk-synthetic-first")
        let b = try store.bind(provider: .deepSeek, name: "B", text: "sk-synthetic-rejected")
        guard case .deepSeek(let good)? = store.sessions[a.id],
              case .deepSeek(let rejected)? = store.sessions[b.id] else {
            Issue.record("Expected one independent DeepSeek session per account")
            return
        }
        await good.refresh()
        let prior = try #require(good.snapshot)
        await store.refreshMenu(force: true)
        #expect(good.snapshot == prior)
        #expect(good.errorMessage == nil)
        #expect(rejected.snapshot == nil)
        #expect(rejected.errorMessage != nil)
        #expect(store.menuAccounts == [b])
        store.activate(a.id)
        await store.refreshMenu(force: true)
        #expect(good.snapshot?.balances.first?.total == 75)
        #expect(rejected.errorMessage != nil)
        #expect(store.menuAccounts == [a])
    }
}
