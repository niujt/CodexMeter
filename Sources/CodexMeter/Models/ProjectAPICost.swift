import Foundation

struct ProjectAPICost: Sendable, Equatable {
    var usd: Decimal = 0
    var pricedTokens = 0
    var unknownPriceTokens = 0
    var missingBreakdownTokens = 0

    var unpricedTokens: Int { unknownPriceTokens + missingBreakdownTokens }

    private struct Rate {
        let input: Decimal
        let cachedInput: Decimal?
        let output: Decimal

        func cost(for usage: TokenUsage) -> Decimal {
            (Decimal(usage.uncachedInput) * input
                + Decimal(usage.cachedInputPortion) * (cachedInput ?? 0)
                + Decimal(usage.output) * output) / 1_000_000
        }
    }

    static let pricingURL = URL(string: "https://developers.openai.com/api/docs/pricing")!
    static let pricingDate = "2026-12-05"

    // USD per million text tokens at Standard short-context rates.
    // Retired Codex IDs use their published model-page rates for historical usage.
    private static let rates: [String: Rate] = [
        "gpt-6.2-astra": Rate(input: 8, cachedInput: 0.4, output: 40),
        "gpt-6.2-sol": Rate(input: 2, cachedInput: 0.1, output: 10),
        "gpt-6-astra": Rate(input: 10, cachedInput: 1, output: 50),
        "gpt-6.1-sol": Rate(input: 2, cachedInput: 0.1, output: 10),
        "gpt-6.1-terra": Rate(input: 1, cachedInput: 0.05, output: 5),
        "gpt-6-luna": Rate(input: 0.1, cachedInput: 0.01, output: 0.5),
        "gpt-6-sol": Rate(input: 2, cachedInput: 0.2, output: 10),
        "gpt-5.6-sol": Rate(input: 5, cachedInput: 0.5, output: 30),
        "gpt-5.6-terra": Rate(input: 2, cachedInput: 0.2, output: 12),
        "gpt-5.6-luna": Rate(input: 0.2, cachedInput: 0.02, output: 1.2),
        "gpt-5.5": Rate(input: 5, cachedInput: 0.5, output: 30),
        "gpt-5.5-pro": Rate(input: 30, cachedInput: nil, output: 180),
        "gpt-5.4": Rate(input: 2.5, cachedInput: 0.25, output: 15),
        "gpt-5.4-pro": Rate(input: 30, cachedInput: nil, output: 180),
        "gpt-5.4-mini": Rate(input: 0.75, cachedInput: 0.075, output: 4.5),
        "gpt-5.4-nano": Rate(input: 0.2, cachedInput: 0.02, output: 1.25),
        "gpt-5.3-codex": Rate(input: 1.75, cachedInput: 0.175, output: 14),
        "gpt-5.2-codex": Rate(input: 1.75, cachedInput: 0.175, output: 14),
        "gpt-5.2": Rate(input: 1.75, cachedInput: 0.175, output: 14),
        "gpt-5.2-pro": Rate(input: 21, cachedInput: nil, output: 168),
        "gpt-5.1-codex-max": Rate(input: 1.25, cachedInput: 0.125, output: 10),
        "gpt-5.1-codex-mini": Rate(input: 0.25, cachedInput: 0.025, output: 2),
        "gpt-5.1-codex": Rate(input: 1.25, cachedInput: 0.125, output: 10),
        "gpt-5.1": Rate(input: 1.25, cachedInput: 0.125, output: 10),
        "gpt-5-codex": Rate(input: 1.25, cachedInput: 0.125, output: 10),
        "gpt-5": Rate(input: 1.25, cachedInput: 0.125, output: 10),
        "gpt-5-mini": Rate(input: 0.25, cachedInput: 0.025, output: 2),
        "gpt-5-nano": Rate(input: 0.05, cachedInput: 0.005, output: 0.4)
    ]

    static func estimate(model: String, tokens: Int, breakdown: TokenUsage) -> Self {
        guard let rate = rates[model] else { return Self(unknownPriceTokens: tokens) }
        guard breakdown.cachedInput == 0 || rate.cachedInput != nil else {
            return Self(unknownPriceTokens: tokens)
        }
        return Self(usd: rate.cost(for: breakdown), pricedTokens: breakdown.total,
                    missingBreakdownTokens: tokens - breakdown.total)
    }

    static func + (lhs: Self, rhs: Self) -> Self {
        Self(usd: lhs.usd + rhs.usd, pricedTokens: lhs.pricedTokens + rhs.pricedTokens,
             unknownPriceTokens: lhs.unknownPriceTokens + rhs.unknownPriceTokens,
             missingBreakdownTokens: lhs.missingBreakdownTokens + rhs.missingBreakdownTokens)
    }

    func cny(at yuanPerDollar: Decimal) -> Decimal? {
        guard pricedTokens > 0, yuanPerDollar > 0, !yuanPerDollar.isNaN else { return nil }
        let value = usd * yuanPerDollar
        return value.isNaN ? nil : value
    }
}
