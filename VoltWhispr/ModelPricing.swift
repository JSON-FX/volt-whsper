import Foundation

/// Published list prices, in dollars per million tokens. The APIs return token
/// counts but never a cost, so cost is computed here and frozen into each
/// `UsageRecord` at capture time.
///
/// Sources, both captured 2026-07-28 (re-verify against these pages when
/// editing, and update the date):
///   - Anthropic: https://platform.claude.com/docs/en/pricing
///   - DeepSeek:  https://api-docs.deepseek.com/quick_start/pricing
///
/// There is no pricing API on either side, so this table is maintained by hand.
/// Prices are a one-line edit to update. The one moving part is Claude Sonnet 5's
/// introductory rate, which reverts to standard after 2026-08-31 — handled
/// date-aware below so it switches on its own with no future code change, and
/// records captured before the cutover keep the intro rate they were billed.
enum ModelPricing {
    struct Rate: Equatable {
        /// Uncached input — what a cache *miss* costs.
        let inputPerMTok: Double
        /// Input served from the provider's prompt cache. `nil` means the
        /// provider doesn't discount cached input (or we never hit its cache),
        /// in which case cached tokens bill at `inputPerMTok`.
        let cachedInputPerMTok: Double?
        let outputPerMTok: Double

        init(inputPerMTok: Double, cachedInputPerMTok: Double? = nil, outputPerMTok: Double) {
            self.inputPerMTok = inputPerMTok
            self.cachedInputPerMTok = cachedInputPerMTok
            self.outputPerMTok = outputPerMTok
        }
    }

    /// End of Sonnet 5 introductory pricing: 2026-09-01 00:00 UTC.
    static let sonnetIntroEnd: Date = {
        var c = DateComponents()
        c.year = 2026; c.month = 9; c.day = 1
        c.timeZone = TimeZone(identifier: "UTC")
        return Calendar(identifier: .gregorian).date(from: c) ?? .distantFuture
    }()

    /// The effective rate for a model at a given date, or `nil` for a model we
    /// don't have a price for (its usage is still tracked, just as "unpriced").
    static func rate(for modelID: String, on date: Date = Date()) -> Rate? {
        switch modelID {
        // MARK: Anthropic — we send no `cache_control`, so cached input never
        // applies and these carry no discounted rate.
        case "claude-haiku-4-5":
            return Rate(inputPerMTok: 1.00, outputPerMTok: 5.00)
        case "claude-sonnet-5":
            return date < sonnetIntroEnd
                ? Rate(inputPerMTok: 2.00, outputPerMTok: 10.00)   // intro
                : Rate(inputPerMTok: 3.00, outputPerMTok: 15.00)   // standard
        case "claude-opus-4-8":
            return Rate(inputPerMTok: 5.00, outputPerMTok: 25.00)
        case "claude-fable-5":
            return Rate(inputPerMTok: 10.00, outputPerMTok: 50.00)

        // MARK: DeepSeek — context caching is automatic (no opt-in), and the
        // hit rate is ~1/50th of the miss rate, so the split is worth modelling:
        // billing every input token at the miss rate overstates cost badly for
        // our large, constant system prompt.
        case "deepseek-v4-flash":
            return Rate(inputPerMTok: 0.14, cachedInputPerMTok: 0.0028, outputPerMTok: 0.28)
        case "deepseek-v4-pro":
            return Rate(inputPerMTok: 0.435, cachedInputPerMTok: 0.003625, outputPerMTok: 0.87)

        default:
            return nil
        }
    }

    /// Dollar cost for a token count, or `nil` if the model is unpriced.
    ///
    /// `inputTokens` is the TOTAL input, `cachedInputTokens` the portion of it
    /// served from cache — so the uncached remainder is the difference, and
    /// passing `cachedInputTokens: 0` prices everything at the full input rate
    /// exactly as before.
    static func cost(modelID: String,
                     inputTokens: Int,
                     cachedInputTokens: Int = 0,
                     outputTokens: Int,
                     on date: Date = Date()) -> Double? {
        guard let r = rate(for: modelID, on: date) else { return nil }
        // Clamp: a provider reporting more cached tokens than total input would
        // otherwise make the uncached count negative and refund the user.
        let cached = min(max(cachedInputTokens, 0), max(inputTokens, 0))
        let uncached = max(inputTokens, 0) - cached
        return Double(uncached) / 1_000_000 * r.inputPerMTok
            + Double(cached) / 1_000_000 * (r.cachedInputPerMTok ?? r.inputPerMTok)
            + Double(max(outputTokens, 0)) / 1_000_000 * r.outputPerMTok
    }
}
