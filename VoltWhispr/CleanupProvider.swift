import Foundation

/// A pluggable text-cleanup backend. Both the on-device (Apple Intelligence)
/// and Claude implementations conform to this.
protocol CleanupProvider {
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
