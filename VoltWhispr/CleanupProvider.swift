import Foundation

/// A pluggable text-cleanup backend. Both the on-device (Apple Intelligence)
/// and Claude implementations conform to this.
///
/// `: Sendable` (added for Task 9): `DictationController` is `@MainActor`
/// and holds providers as `any CleanupProvider` existentials, calling
/// `await provider.clean(transcript)` from its main-actor-isolated method.
/// Swift 6 requires a value crossing an isolation boundary on an `await`
/// call to a nonisolated method to be `Sendable` — without this refinement
/// the compiler rejects that call with "sending 'provider' risks causing
/// data races" (sending a main-actor-isolated value to the nonisolated
/// `clean` method). Both real conformers, `ClaudeCleanupService` and
/// `AppleIntelligenceCleanupService`, are structs whose only stored
/// properties are already-Sendable types (`String`, `URLSession`), so they
/// remain conformant with no changes. Same pattern as Task 7's
/// `SpeechDictating: Sendable`.
protocol CleanupProvider: Sendable {
    func clean(_ transcript: String) async throws -> String
}

enum CleanupError: Error, Equatable {
    case appleIntelligenceUnavailable(reason: String)
    case missingAPIKey
    case network(String)
    case apiError(String)
    case refused
    case invalidResponse
    case emptyTranscript
}

enum CleanupPrompt {
    static let system = """
    You clean up raw speech-to-text dictation transcripts. Remove filler words \
    and false starts, fix punctuation and capitalization, but never change the \
    speaker's meaning or add content that wasn't spoken. Output only the cleaned \
    text and nothing else — no preamble, no quotes.
    """
}
