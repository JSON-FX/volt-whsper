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

    init(instructions: String = CleanupPrompt.system) {
        self.instructions = instructions
    }

    func clean(_ transcript: String) async throws -> String {
        let session = LanguageModelSession(instructions: instructions)
        let response = try await session.respond(to: transcript)
        return response.content.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
