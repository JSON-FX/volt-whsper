import Foundation

/// Anthropic's public list prices, in dollars per million tokens. The Messages
/// API returns token counts but never a cost, so cost is computed here and
/// frozen into each `UsageRecord` at capture time.
///
/// Source: Anthropic's published rates at https://platform.claude.com/docs/en/pricing
/// (and .../about-claude/models/overview), captured 2026-06-24. There is no
/// pricing API, so this table is maintained by hand — re-verify against that
/// page when editing, and update the date above.
///
/// Prices are a one-line edit to update. The one moving part is Claude Sonnet 5's
/// introductory rate, which reverts to standard after 2026-08-31 — handled
/// date-aware below so it switches on its own with no future code change, and
/// records captured before the cutover keep the intro rate they were billed.
enum ModelPricing {
    struct Rate: Equatable {
        let inputPerMTok: Double
        let outputPerMTok: Double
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
        default:
            return nil
        }
    }

    /// Dollar cost for a token count, or `nil` if the model is unpriced.
    static func cost(modelID: String, inputTokens: Int, outputTokens: Int, on date: Date = Date()) -> Double? {
        guard let r = rate(for: modelID, on: date) else { return nil }
        return Double(inputTokens) / 1_000_000 * r.inputPerMTok
            + Double(outputTokens) / 1_000_000 * r.outputPerMTok
    }
}
