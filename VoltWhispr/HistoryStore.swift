import Foundation

/// The seam `DictationController` depends on to record a cleaned dictation
/// output, so it's mockable in tests without pulling in file I/O.
///
/// Plain (non-`Sendable`) protocol conformed to by a `@MainActor` type
/// (`HistoryStore`) below — that conformance is written as `@MainActor
/// HistoryRecording` (an isolated conformance) so its main-actor-isolated
/// `add(_:)` can satisfy this otherwise-nonisolated requirement. Every real
/// call to `history.add(_:)` in the app happens from `DictationController`
/// (itself `@MainActor`), so this isolation is safe in practice; the mock
/// conformer (`MockHistory` in tests) is a plain nonisolated class, which
/// trivially satisfies the nonisolated requirement from either side.
protocol HistoryRecording: AnyObject {
    func add(_ text: String)
}

/// Persistent store of past dictation outputs, backed by a JSON file at
/// `defaultURL` (or an injected `url`, for tests). The app is not sandboxed,
/// so a plain file under Application Support needs no extra entitlements.
@MainActor
final class HistoryStore: ObservableObject, @MainActor HistoryRecording {
    /// Newest first.
    @Published private(set) var records: [DictationRecord] = []

    private let url: URL

    /// `~/Library/Application Support/VoltWhispr/history.json`. Creates the
    /// containing directory if it doesn't exist yet. `nonisolated` because it
    /// touches no actor-isolated state — just filesystem paths — which also
    /// keeps it safe to reference as `init`'s default argument.
    nonisolated static var defaultURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        let dir = base.appendingPathComponent("VoltWhispr", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("history.json")
    }

    init(url: URL = HistoryStore.defaultURL) {
        self.url = url
        load()
    }

    /// Records a cleaned dictation output at the front of the list (newest
    /// first). No-ops for empty/whitespace-only text — nothing worth
    /// remembering, and keeps accidental blank entries out of the history.
    func add(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        records.insert(DictationRecord(text: trimmed, date: Date()), at: 0)
        save()
    }

    func delete(_ id: UUID) {
        records.removeAll { $0.id == id }
        save()
    }

    func clearAll() {
        records = []
        save()
    }

    var totalWords: Int { records.reduce(0) { $0 + $1.wordCount } }

    /// Fail-soft: a missing or corrupt file just yields an empty history —
    /// never crashes the app on launch.
    private func load() {
        guard let data = try? Data(contentsOf: url) else { records = []; return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        records = (try? decoder.decode([DictationRecord].self, from: data)) ?? []
    }

    /// Fail-soft: a write error (e.g. disk full, permissions) is swallowed —
    /// losing the persisted copy of this one save beats crashing mid-dictation.
    private func save() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(records) else { return }
        try? data.write(to: url, options: .atomic)
    }
}
