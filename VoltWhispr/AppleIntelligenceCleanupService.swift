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
    let options: CleanupOptions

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
    content. Format the result to fit the content: bullets for lists, a \
    numbered list for steps, paragraphs otherwise (only when it genuinely fits).
    """

    init(instructions: String = AppleIntelligenceCleanupService.defaultInstructions,
         options: CleanupOptions = .init()) {
        self.instructions = instructions
        self.options = options
    }

    func clean(_ transcript: String) async throws -> CleanupResult {
        let session = LanguageModelSession(
            instructions: instructions + CleanupPrompt.styleClause(options.style) + CleanupPrompt.vocabularyClause(options.vocabulary) + CleanupPrompt.appContextClause(options.appContext)
        )
        let prompt = CleanupPrompt.userMessage(for: transcript)
        do {
            let response = try await session.respond(to: prompt)
            // On-device: nothing is billed, so no usage is reported.
            return CleanupResult(text: response.content.trimmingCharacters(in: .whitespacesAndNewlines))
        } catch is LanguageModelSession.GenerationError {
            // The on-device model's safety guardrails can false-positive on
            // ordinary dictation ("Response may contain sensitive or unsafe
            // content"). Surface as a domain error so the controller can fall
            // back to Claude (if configured) rather than failing outright.
            throw CleanupError.refused
        }
    }
}
