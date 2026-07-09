import Foundation

/// The seam `DictationController` depends on to record a metered cleanup, so
/// it's mockable in tests without file I/O. Same isolation pattern as
/// `HistoryRecording`: a plain (nonisolated) requirement satisfied by a
/// `@MainActor` type via an isolated conformance, and always called from
/// `DictationController` (itself `@MainActor`).
protocol UsageRecording: AnyObject {
    func record(_ record: UsageRecord)
}

/// Persistent store of metered cleanups, backed by a JSON file next to the
/// dictation history. Mirrors `HistoryStore`: newest-first, fail-soft load/save,
/// no sandbox so a plain Application Support file needs no entitlement.
@MainActor
final class UsageStore: ObservableObject, @MainActor UsageRecording {
    /// Newest first.
    @Published private(set) var records: [UsageRecord] = []

    private let url: URL

    /// `~/Library/Application Support/VoltWhispr/usage.json`.
    nonisolated static var defaultURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        let dir = base.appendingPathComponent("VoltWhispr", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("usage.json")
    }

    init(url: URL = UsageStore.defaultURL) {
        self.url = url
        load()
    }

    func record(_ record: UsageRecord) {
        records.insert(record, at: 0)
        save()
    }

    func clearAll() {
        records = []
        save()
    }

    /// Fail-soft: a missing or corrupt file just yields empty usage.
    private func load() {
        guard let data = try? Data(contentsOf: url) else { records = []; return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        records = (try? decoder.decode([UsageRecord].self, from: data)) ?? []
    }

    /// Fail-soft: a write error is swallowed — losing this one save beats
    /// crashing mid-dictation.
    private func save() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(records) else { return }
        try? data.write(to: url, options: .atomic)
    }
}

/// Pure, testable aggregation of usage records — totals, the current-month
/// slice, and a per-model rollup. No actor isolation, so it's safe to call from
/// a `View` body or a test. (Same split as `HistorySections` vs `HistoryStore`.)
enum UsageSummary {
    struct Totals: Equatable {
        let cost: Double
        let inputTokens: Int
        let outputTokens: Int
        let count: Int
        /// True if any record in the set had no known price (cost excluded).
        let hasUnpriced: Bool
    }

    /// One model's slice of usage, for the "By model" breakdown.
    struct ModelTotal: Identifiable, Equatable {
        let modelID: String
        let count: Int
        let inputTokens: Int
        let outputTokens: Int
        let cost: Double
        let hasUnpriced: Bool
        var id: String { modelID }
    }

    static func totals(_ records: [UsageRecord]) -> Totals {
        Totals(
            cost: records.compactMap(\.costUSD).reduce(0, +),
            inputTokens: records.reduce(0) { $0 + $1.inputTokens },
            outputTokens: records.reduce(0) { $0 + $1.outputTokens },
            count: records.count,
            hasUnpriced: records.contains { $0.costUSD == nil }
        )
    }

    /// Records in the same calendar month + year as `now`.
    static func currentMonth(_ records: [UsageRecord], now: Date = Date(), calendar: Calendar = .current) -> [UsageRecord] {
        records.filter { calendar.isDate($0.date, equalTo: now, toGranularity: .month) }
    }

    /// Per-model totals, most-expensive first.
    static func byModel(_ records: [UsageRecord]) -> [ModelTotal] {
        Dictionary(grouping: records, by: \.modelID).map { modelID, recs in
            ModelTotal(
                modelID: modelID,
                count: recs.count,
                inputTokens: recs.reduce(0) { $0 + $1.inputTokens },
                outputTokens: recs.reduce(0) { $0 + $1.outputTokens },
                cost: recs.compactMap(\.costUSD).reduce(0, +),
                hasUnpriced: recs.contains { $0.costUSD == nil }
            )
        }
        .sorted { $0.cost > $1.cost }
    }
}
