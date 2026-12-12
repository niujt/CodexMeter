import Foundation
import Testing
@testable import CodexMeter

// Exercise only identities and import parsing. No test accesses the system keychain.
struct APIKeychainAccountsTests {
    @Test func legacyIdentitiesRemainReadableWithoutMigration() {
        let openAI = APIKeychain()
        #expect(openAI.service == "com.codexmeter.CodexMeter.openai-billing")
        #expect(openAI.account == "organization-admin-key")
        let deepSeek = APIKeychain(provider: .deepSeek)
        #expect(deepSeek.service == "com.codexmeter.CodexMeter.deepseek-balance")
        #expect(deepSeek.account == "user-api-key")
        #expect(Set(APIKeychain.Provider.allCases.map { APIKeychain(provider: $0).service }).count == 3)
    }

    @Test func accountIdentityIsStableAndDistinctAcrossProviders() throws {
        let first = UUID(), second = UUID()
        let providers = APIKeychain.Provider.allCases
        #expect(Set(providers.map(\.rawValue)) == ["openai", "deepseek", "grok"])
        var names = Set<String>()
        for provider in providers {
            let data = try JSONEncoder().encode(provider)
            let decoded = try JSONDecoder().decode(APIKeychain.Provider.self, from: data)
            let original = APIKeychain(provider: provider, accountID: first)
            let restored = APIKeychain(provider: decoded, accountID: first)
            #expect(original.account == restored.account)
            #expect(original.service == restored.service)
            names.insert(APIKeychain(provider: provider).account)
            names.insert(original.account)
            names.insert(APIKeychain(provider: provider, accountID: second).account)
        }
        #expect(names.count == providers.count * 3)
    }

    @Test func previousProvidersStillRequireTheirKeyFormat() throws {
        for provider in [APIKeychain.Provider.openAI, .deepSeek] {
            let value = "sk-test_key_123456789"
            #expect(try APIKeychain.extract(from: "API_KEY=\"\(value)\"", provider: provider) == value)
            for invalid in ["sk-short", "test-token", "\(value)\n\(value)"] {
                #expect(throws: APIBillingError.invalidKey) {
                    try APIKeychain.extract(from: invalid, provider: provider)
                }
            }
        }
    }

    @Test func rejectsMismatchedServiceAssignmentsAndMixedFiles() {
        for (provider, text) in [(APIKeychain.Provider.grok, "OPENAI_API_KEY=sk-synthetic-first"),
                                 (.deepSeek, "XAI_MANAGEMENT_KEY=sk-synthetic-first"),
                                 (.openAI, "export deepseek_api_key=sk-synthetic-first"),
                                 (.openAI, "sk-synthetic-first\nXAI_MANAGEMENT_KEY=example"),
                                 (.deepSeek, "extra sk-synthetic-first")] {
            #expect(throws: APIBillingError.invalidKey) {
                try APIKeychain.extract(from: text, provider: provider)
            }
        }
    }

    @Test func grokAcceptsOneOpaqueBearerOrOneAssignment() throws {
        for value in ["example-token", "test.sample_~+/==", "YWJjZA==", "YWJjZGU="] {
            #expect(APIKeychain.isValid(value, provider: .grok))
            for text in [" \(value)\n", "XAI_API_KEY=\"\(value)\"", "export TOKEN='\(value)'", "TOKEN = \(value)"] {
                #expect(try APIKeychain.extract(from: text, provider: .grok) == value)
            }
        }
        for text in ["", "  ", "XAI_API_KEY=", "VAR=''", "TOKEN=\"unmatched", "a b", "a\nb",
                     "TOKEN=a OTHER=b", "TOKEN=a\nOTHER=b", "a\r\nX-Header: b", "Bearer value", "=="] {
            #expect(throws: APIBillingError.invalidKey) {
                try APIKeychain.extract(from: text, provider: .grok)
            }
        }
    }
}
