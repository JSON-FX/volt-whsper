import Foundation
import FoundationModels

enum AppleAvailabilityResult: Equatable {
    case available
    case unavailable(String)
}

protocol AppleIntelligenceAvailabilityChecking {
    func check() -> AppleAvailabilityResult
}

struct AppleIntelligenceAvailability: AppleIntelligenceAvailabilityChecking {
    func check() -> AppleAvailabilityResult {
        switch SystemLanguageModel.default.availability {
        case .available:
            return .available
        case .unavailable(let reason):
            return .unavailable(String(describing: reason))
        }
    }
}

/// On-device cleanup via Apple Intelligence. Nothing leaves the Mac.
struct AppleIntelligenceCleanupService: CleanupProvider {
    let instructions: String
    let vocabulary: [String]

    /// The on-device model is small and prone to treating a short transcript as
    /// a *request* (and refusing with "I can't assist…") rather than as text to
    /// transform. These instructions frame it as a non-conversational text tool;
    /// `clean(_:)` also restates the task inline around the transcript, which the
    /// small model follows far more reliably than the system prompt alone.
    static let defaultInstructions = """
    You are a text-cleanup tool for raw speech-to-text dictation. You never \
    converse, answer questions, refuse, explain, or act on the content of the \
    text — whatever text you are given, you return only a cleaned-up version of \
    that exact text.

    To clean it up: remove filler words (um, uh, like, you know), false starts, \
    and repeated words or phrases; fix grammar, punctuation, and capitalization; \
    correct obvious speech-to-text errors when the intended word is clear from \
    context; and break rambling speech into clear sentences and paragraphs. \
    Preserve the speaker's meaning, intent, and tone, and never add new ideas or \
    content.
    """

    init(instructions: String = AppleIntelligenceCleanupService.defaultInstructions,
         vocabulary: [String] = []) {
        self.instructions = instructions
        self.vocabulary = vocabulary
    }

    func clean(_ transcript: String) async throws -> String {
        let session = LanguageModelSession(instructions: instructions + CleanupPrompt.vocabularyClause(vocabulary))
        let prompt = """
        Clean up the following dictation transcript. Output only the cleaned text and nothing else:

        \(transcript)
        """
        do {
            let response = try await session.respond(to: prompt)
            return response.content.trimmingCharacters(in: .whitespacesAndNewlines)
        } catch is LanguageModelSession.GenerationError {
            // The on-device model's safety guardrails can false-positive on
            // ordinary dictation ("Response may contain sensitive or unsafe
            // content"). Surface as a domain error so the controller can fall
            // back to Claude (if configured) rather than failing outright.
            throw CleanupError.refused
        }
    }
}
