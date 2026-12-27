import Foundation
import Observation

/// Only the public label and a reference to a local Keychain item are persisted.
struct APIAccount: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    let provider: APIKeychain.Provider
    var name: String
    let usesOriginalSlot: Bool

    var keychain: APIKeychain {
        APIKeychain(provider: provider, accountID: usesOriginalSlot ? nil : id)
    }
}

@MainActor
struct APIAccountCredentials {
    var read: (APIKeychain) throws -> String?
    var write: (APIKeychain, String) throws -> Void
    var remove: (APIKeychain) throws -> Void

    static let system = Self(read: { try $0.read() }, write: { try $0.save($1) }, remove: { try $0.remove() })
}

extension APIKeychain.Provider {
    var title: String {
        switch self {
        case .openAI: "OpenAI"
        case .deepSeek: "DeepSeek"
        }
    }
}

enum APIAccountError: LocalizedError {
    case invalidName, duplicateName, duplicateKey, invalidKey, unavailable, corruptIndex

    var errorDescription: String? {
        switch self {
        case .invalidName: "请输入 1 到 24 个字符的账户名称，请勿填写密钥。"
        case .duplicateName: "该服务商已有同名账户，请换一个名称。"
        case .duplicateKey: "该密钥已绑定，请直接查看已绑定的账户。"
        case .invalidKey: "密钥格式无效，请检查服务商并只输入一个密钥。"
        case .unavailable: "未能访问本机钥匙串，请解锁后重试。"
        case .corruptIndex: "账户列表暂时无法读取，已保留原始配置。"
        }
    }
}

@MainActor
enum APIAccountSession: Sendable {
    case openAI(APIBillingStore)
    case deepSeek(DeepSeekBalanceStore)

    init(account: APIAccount, credentials: APIAccountCredentials) {
        let slot = account.keychain
        let read = { try credentials.read(slot) }
        let write: (String) throws -> Void = { try credentials.write(slot, $0) }
        switch account.provider {
        case .openAI:
            self = .openAI(APIBillingStore(accountID: account.id,
                defaultBudget: account.usesOriginalSlot || account.name == "默认账户" ? .standard : nil,
                readKey: read, writeKey: write))
        case .deepSeek: self = .deepSeek(DeepSeekBalanceStore(readKey: read, writeKey: write))
        }
    }

    var identity: ObjectIdentifier {
        switch self {
        case .openAI(let store): ObjectIdentifier(store)
        case .deepSeek(let store): ObjectIdentifier(store)
        }
    }

    var isRefreshing: Bool {
        switch self {
        case .openAI(let store): store.isRefreshing
        case .deepSeek(let store): store.isRefreshing
        }
    }

    func refresh(force: Bool) async {
        switch self {
        case .openAI(let store): await store.refresh(force: force)
        case .deepSeek(let store): await store.refresh(force: force)
        }
    }

    func invalidate() {
        switch self {
        case .openAI(let store): store.invalidate()
        case .deepSeek(let store): store.invalidate()
        }
    }
}

@MainActor @Observable
final class APIAccountStore {
    static let shared = APIAccountStore()
    static let indexKey = "codexMeter.apiAccounts.v1"
    private struct Index: Codable {
        var accounts: [APIAccount] = []
        // Keep activation order independent of the stable Dashboard display order.
        var recent: [UUID] = []

        init() {}

        // Ignore retired accounts without reading or removing their Keychain items.
        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            var entries = try container.nestedUnkeyedContainer(forKey: .accounts)
            var retired = Set<UUID>()
            while !entries.isAtEnd {
                let entry = try entries.superDecoder()
                let fields = try entry.container(keyedBy: AccountKey.self)
                if try fields.decode(String.self, forKey: .provider) == "grok" {
                    retired.insert(try fields.decode(UUID.self, forKey: .id))
                } else {
                    accounts.append(try APIAccount(from: entry))
                }
            }
            recent = try container.decode([UUID].self, forKey: .recent).filter { !retired.contains($0) }
        }

        private enum AccountKey: CodingKey { case provider, id }
    }

    private let defaults: UserDefaults
    private let credentials: APIAccountCredentials
    private let makeSession: (APIAccount, APIAccountCredentials) -> APIAccountSession
    private var index = Index()
    private(set) var sessions: [UUID: APIAccountSession] = [:]
    private(set) var loadError: APIAccountError?
    private var prepared = false

    init(defaults: UserDefaults = .standard, credentials: APIAccountCredentials = .system,
         makeSession: @escaping (APIAccount, APIAccountCredentials) -> APIAccountSession = {
             APIAccountSession(account: $0, credentials: $1)
         }) {
        self.defaults = defaults
        self.credentials = credentials
        self.makeSession = makeSession
    }

    var accounts: [APIAccount] { index.accounts }
    var menuAccounts: [APIAccount] {
        APIKeychain.Provider.allCases.compactMap { provider in
            let candidates = accounts.filter { $0.provider == provider }
            let active = index.recent.first { id in candidates.contains { $0.id == id } }
            return candidates.first { $0.id == active } ?? candidates.first
        }
    }

    /// Run on demand, never when a hidden popover or a preview is constructed.
    func prepare() {
        #if CODEX_HEALTH_PREVIEW
        guard self !== Self.shared else { return }
        #endif
        guard !prepared else { return }
        var loaded = Index()
        if let value = defaults.object(forKey: Self.indexKey) {
            guard let data = value as? Data,
                  let saved = try? JSONDecoder().decode(Index.self, from: data),
                  Set(saved.accounts.map(\.id)).count == saved.accounts.count,
                  Set(saved.accounts.filter(\.usesOriginalSlot).map(\.provider)).count == saved.accounts.filter(\.usesOriginalSlot).count else {
                loadError = .corruptIndex
                return
            }
            loaded = saved
        }
        var failed = false
        var migrated = false
        for provider in [APIKeychain.Provider.openAI, .deepSeek] {
            guard !loaded.accounts.contains(where: { $0.provider == provider && $0.usesOriginalSlot }) else { continue }
            do {
                guard try credentials.read(APIKeychain(provider: provider)) != nil else { continue }
                loaded.accounts.append(APIAccount(id: UUID(), provider: provider, name: "默认账户",
                                                   usesOriginalSlot: true))
                migrated = true
            } catch { failed = true }
        }
        for account in loaded.accounts where sessions[account.id] == nil {
            sessions[account.id] = makeSession(account, credentials)
        }
        index = loaded
        if migrated { persist() }
        loadError = failed ? .unavailable : nil
        prepared = !failed
    }

    func activate(_ id: UUID) {
        guard sessions[id] != nil, index.recent.first != id else { return }
        recordActivity(id)
    }

    private func recordActivity(_ id: UUID) {
        index.recent.removeAll { $0 == id }
        index.recent.insert(id, at: 0)
        persist()
    }

    @discardableResult
    func bind(provider: APIKeychain.Provider, name: String, text: String,
              replacing id: UUID? = nil) throws -> APIAccount {
        prepare()
        if let loadError { throw loadError }
        let old = accounts.first { $0.id == id }
        guard id == nil || old?.provider == provider else { throw APIAccountError.unavailable }
        let label = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let key: String
        do { key = try APIKeychain.extract(from: text, provider: provider) }
        catch { throw APIAccountError.invalidKey }
        guard (1...24).contains(label.count), !label.contains(key),
              !label.contains("sk-"), !label.contains("xai-"),
              label.rangeOfCharacter(from: .controlCharacters) == nil else { throw APIAccountError.invalidName }
        for existing in accounts where existing.id != id {
            if existing.provider == provider && existing.name.localizedCaseInsensitiveCompare(label) == .orderedSame {
                throw APIAccountError.duplicateName
            }
            let stored: String?
            do { stored = try credentials.read(existing.keychain) } catch { throw APIAccountError.unavailable }
            if stored == key {
                throw APIAccountError.duplicateKey
            }
        }
        let account = APIAccount(id: id ?? UUID(), provider: provider, name: label,
                                 usesOriginalSlot: old?.usesOriginalSlot ?? false)
        do { try credentials.write(account.keychain, key) } catch { throw APIAccountError.unavailable }
        sessions[account.id]?.invalidate()
        sessions[account.id] = makeSession(account, credentials)
        if let position = index.accounts.firstIndex(where: { $0.id == account.id }) {
            index.accounts[position] = account
        } else {
            index.accounts.append(account)
        }
        recordActivity(account.id)
        return account
    }

    func unbind(_ id: UUID) throws {
        guard let account = accounts.first(where: { $0.id == id }) else { return }
        do { try credentials.remove(account.keychain) } catch { throw APIAccountError.unavailable }
        sessions.removeValue(forKey: id)?.invalidate()
        index.accounts.removeAll { $0.id == id }
        index.recent.removeAll { $0 == id }
        persist()
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(index) { defaults.set(data, forKey: Self.indexKey) }
    }

    func refreshMenu(force: Bool = false) async {
        prepare()
        await refreshAccounts(menuAccounts, force: force)
    }

    /// A bulk refresh must never switch the account pinned by a manual action.
    func refreshAccounts(_ targets: [APIAccount], force: Bool) async {
        await withTaskGroup(of: Void.self) { group in
            for account in targets {
                guard let session = sessions[account.id] else { continue }
                group.addTask { await session.refresh(force: force) }
            }
        }
    }
}
