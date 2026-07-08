import Foundation
@testable import VoltWhispr

// @unchecked Sendable: MockSpeech conforms to `SpeechDictating: Sendable`, so
// the class itself must satisfy Sendable. Its `var` tracking properties are
// only ever set/read from @MainActor test methods (DictationControllerTests
// is @MainActor and awaits each `toggle()` before inspecting state), so
// there's no real concurrent access — the compiler just can't derive that
// automatically for a plain class with mutable stored properties.
final class MockSpeech: SpeechDictating, @unchecked Sendable {
    var permissionsGranted = true
    var startError: Error?
    var transcriptToReturn = "hello world"
    private(set) var startCalled = false
    private(set) var finishCalled = false

    func requestPermissions() async -> Bool { permissionsGranted }
    func startRecording() throws { startCalled = true; if let e = startError { throw e } }
    func finishRecording() async -> String { finishCalled = true; return transcriptToReturn }
}

// @unchecked Sendable: same rationale as MockSpeech above — MockProvider
// conforms to `CleanupProvider: Sendable`, so the class must satisfy
// Sendable despite its mutable tracking `var`s. Only ever touched from
// @MainActor test methods.
final class MockProvider: CleanupProvider, @unchecked Sendable {
    var result: Result<String, CleanupError>
    private(set) var receivedTranscript: String?
    init(_ result: Result<String, CleanupError>) { self.result = result }
    func clean(_ transcript: String) async throws -> String {
        receivedTranscript = transcript
        switch result { case .success(let s): return s; case .failure(let e): throw e }
    }
}

final class MockKeychain: KeychainReading {
    var key: String?
    init(key: String? = nil) { self.key = key }
    func readAPIKey() -> String? { key }
}

final class MockAvailability: AppleIntelligenceAvailabilityChecking {
    var result: AppleAvailabilityResult
    init(_ result: AppleAvailabilityResult) { self.result = result }
    func check() -> AppleAvailabilityResult { result }
}

final class MockPasteboard: PasteboardWriting {
    private(set) var written: String?
    func write(_ string: String) { written = string }
}
