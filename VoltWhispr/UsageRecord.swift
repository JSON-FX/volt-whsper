import Foundation

/// One metered (Claude) cleanup: which model ran, how many tokens it used, and
/// the dollar cost — frozen at the moment of the dictation, so a record keeps
/// its real cost even after Anthropic's prices change. On-device Apple
/// Intelligence cleanups are free and produce no `UsageRecord`.
struct UsageRecord: Identifiable, Codable, Equatable {
    let id: UUID
    let date: Date
    let modelID: String
    let inputTokens: Int
    let outputTokens: Int
    /// Frozen dollar cost, or `nil` if the model had no known price at capture.
    let costUSD: Double?

    init(id: UUID = UUID(), date: Date = Date(), modelID: String,
         inputTokens: Int, outputTokens: Int, costUSD: Double?) {
        self.id = id
        self.date = date
        self.modelID = modelID
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.costUSD = costUSD
    }

    var totalTokens: Int { inputTokens + outputTokens }
}
