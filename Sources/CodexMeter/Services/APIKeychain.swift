import Foundation
import Security

struct APIKeychain: Sendable {
    enum Provider: String, Codable, CaseIterable, Sendable {
        case openAI = "openai"
        case deepSeek = "deepseek"
        case grok
    }

    let provider: Provider
    let accountID: UUID?

    init(provider: Provider = .openAI, accountID: UUID? = nil) {
        self.provider = provider
        self.accountID = accountID
    }

    var service: String {
        switch provider {
        case .openAI: "com.codexmeter.CodexMeter.openai-billing"
        case .deepSeek: "com.codexmeter.CodexMeter.deepseek-balance"
        case .grok: "com.codexmeter.CodexMeter.grok"
        }
    }

    var account: String {
        if let accountID { return "\(provider.rawValue)-\(accountID.uuidString.lowercased())" }
        // Preserve the original entries so an upgrade never needs to copy a secret.
        switch provider {
        case .openAI: return "organization-admin-key"
        case .deepSeek: return "user-api-key"
        case .grok: return "grok-api-key"
        }
    }

    static func isValid(_ key: String) -> Bool {
        key.hasPrefix("sk-") && key.count >= 16 && key.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95
        }
    }

    static func isValid(_ key: String, provider: Provider) -> Bool {
        switch provider {
        case .openAI, .deepSeek: isValid(key)
        case .grok: key.wholeMatch(of: #/[A-Za-z0-9._~+/-]+=*/#) != nil
        }
    }

    static func extract(from text: String) throws -> String {
        try extract(from: text, provider: .openAI)
    }

    static func extract(from text: String, provider: Provider) throws -> String {
        let input = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.contains(where: { $0.isNewline }) else { throw APIBillingError.invalidKey }
        var key = input
        if let assignment = input.wholeMatch(of: #/(?:export[ \t]+)?([A-Za-z_][A-Za-z0-9_]*)[ \t]*=[ \t]*(.*)/#) {
            let name = assignment.1.uppercased()
            let expected: Provider?
            if name.hasPrefix("OPENAI_") { expected = .openAI }
            else if name.hasPrefix("DEEPSEEK_") { expected = .deepSeek }
            else if name.hasPrefix("XAI_") || name.hasPrefix("GROK_") { expected = .grok }
            else { expected = nil }
            if let expected, expected != provider { throw APIBillingError.invalidKey }
            // An opaque token can end with base64 padding. An empty, named key assignment is invalid.
            if expected != nil || name.hasSuffix("_KEY") || name == "TOKEN" || !isValid(input, provider: provider) {
                key = String(assignment.2)
            }
        }
        if key.count >= 2, let first = key.first, first == key.last, first == "\"" || first == "'" {
            key = String(key.dropFirst().dropLast())
        }
        guard isValid(key, provider: provider) else { throw APIBillingError.invalidKey }
        return key
    }

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
         kSecAttrAccount as String: account, kSecAttrSynchronizable as String: false]
    }

    func read() throws -> String? {
        var query = query
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw APIBillingError.keychain(status) }
        guard let data = result as? Data, let key = String(data: data, encoding: .utf8),
              Self.isValid(key, provider: provider) else {
            throw APIBillingError.invalidKey
        }
        return key
    }

    func save(_ key: String) throws {
        guard Self.isValid(key, provider: provider) else { throw APIBillingError.invalidKey }
        let attributes: [String: Any] = [kSecValueData as String: Data(key.utf8),
                                      kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var item = query
            attributes.forEach { item[$0.key] = $0.value }
            let added = SecItemAdd(item as CFDictionary, nil)
            guard added == errSecSuccess else { throw APIBillingError.keychain(added) }
        } else if status != errSecSuccess { throw APIBillingError.keychain(status) }
    }

    /// The caller confirms unbinding before removing this exact service/account pair.
    func remove() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw APIBillingError.keychain(status)
        }
    }
}
