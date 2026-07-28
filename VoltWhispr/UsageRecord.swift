import Foundation

/// One metered cleanup: which provider and model ran, how many tokens it used,
/// and the dollar cost — frozen at the moment of the dictation, so a record
/// keeps its real cost even after the vendor's prices change. On-device Apple
/// Intelligence cleanups are free and produce no `UsageRecord`.
struct UsageRecord: Identifiable, Codable, Equatable {
    let id: UUID
    let date: Date
    /// `CloudProvider.rawValue` of the backend that ran this cleanup.
    let providerID: String
    let modelID: String
    /// TOTAL input tokens, cached ones included.
    let inputTokens: Int
    /// The portion of `inputTokens` served from the provider's prompt cache and
    /// billed at its discounted rate.
    let cachedInputTokens: Int
    let outputTokens: Int
    /// Frozen dollar cost, or `nil` if the model had no known price at capture.
    let costUSD: Double?

    init(id: UUID = UUID(), date: Date = Date(),
         providerID: String = CloudProvider.claude.rawValue,
         modelID: String,
         inputTokens: Int, cachedInputTokens: Int = 0, outputTokens: Int,
         costUSD: Double?) {
        self.id = id
        self.date = date
        self.providerID = providerID
        self.modelID = modelID
        self.inputTokens = inputTokens
        self.cachedInputTokens = cachedInputTokens
        self.outputTokens = outputTokens
        self.costUSD = costUSD
    }

    var totalTokens: Int { inputTokens + outputTokens }

    /// Custom decoding so records written before multi-provider support — which
    /// have no `providerID` and no `cachedInputTokens` — still load. Every
    /// pre-existing record was necessarily Claude with no prompt caching, so
    /// those defaults are exact rather than merely safe.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        date = try c.decode(Date.self, forKey: .date)
        providerID = try c.decodeIfPresent(String.self, forKey: .providerID)
            ?? CloudProvider.claude.rawValue
        modelID = try c.decode(String.self, forKey: .modelID)
        inputTokens = try c.decode(Int.self, forKey: .inputTokens)
        cachedInputTokens = try c.decodeIfPresent(Int.self, forKey: .cachedInputTokens) ?? 0
        outputTokens = try c.decode(Int.self, forKey: .outputTokens)
        costUSD = try c.decodeIfPresent(Double.self, forKey: .costUSD)
    }
}
