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
    var finishError: Error?
    var transcriptToReturn = "hello world"
    private(set) var startCalled = false
    // Added for Task 9's busy-state-guard fix: `startCalled` (above) only
    // records *that* a start happened, not *how many*. Guarding against a
    // spurious `startRecording()` firing during `.cleaning` needs a count
    // (e.g. "still 1 after a second toggle() while busy"), so this is
    // ADDED alongside `startCalled` rather than replacing it — every
    // existing test asserting on `startCalled` is untouched.
    private(set) var startCount = 0
    private(set) var finishCalled = false

    func requestPermissions() async -> Bool { permissionsGranted }
    func startRecording() throws {
        startCalled = true
        startCount += 1
        if let e = startError { throw e }
    }
    func finishRecording() async throws -> String {
        finishCalled = true
        if let e = finishError { throw e }
        return transcriptToReturn
    }
}

// @unchecked Sendable: same rationale as MockSpeech above — MockProvider
// conforms to `CleanupProvider: Sendable`, so the class must satisfy
// Sendable despite its mutable tracking `var`s. Only ever touched from
// @MainActor test methods.
final class MockProvider: CleanupProvider, @unchecked Sendable {
    var result: Result<String, CleanupError>
    /// Token usage to report on success. `nil` mimics on-device Apple
    /// Intelligence (free); set it to mimic a metered Claude response.
    var usage: TokenUsage?
    private(set) var receivedTranscript: String?
    init(_ result: Result<String, CleanupError>, usage: TokenUsage? = nil) {
        self.result = result
        self.usage = usage
    }
    func clean(_ transcript: String) async throws -> CleanupResult {
        receivedTranscript = transcript
        switch result {
        case .success(let s): return CleanupResult(text: s, usage: usage)
        case .failure(let e): throw e
        }
    }
}

// Added for Task 9's busy-state-guard fix: a cleanup provider whose
// `clean(_:)` suspends until the test calls `release()`. Lets
// `DictationControllerTests.testToggleIgnoredWhileCleaning` deterministically
// hold the controller in `.cleaning` (busy) and exercise `toggle()`'s guard
// against a second hotkey press while cleanup is in flight — no sleeps,
// just continuations, so ordering is exact.
//
// @unchecked Sendable: same rationale as MockSpeech/MockProvider above —
// BlockingProvider conforms to `CleanupProvider: Sendable`, so the class
// must satisfy Sendable despite its mutable continuation-tracking state.
// `clean(_:)` is a nonisolated protocol requirement, invoked via `await`
// from `DictationController`'s @MainActor `stopAndClean()`; a nonisolated
// `async` function doesn't hop off the caller's executor on its own, so it
// keeps running on the main actor until *it* suspends. `waitUntilCleanStarted()`
// and `release()` are likewise only ever called directly from the @MainActor
// test method. So every access here is in fact serialized on the main actor
// — the compiler just can't derive that automatically for a plain class.
final class BlockingProvider: CleanupProvider, @unchecked Sendable {
    /// What `clean(_:)` returns once released.
    var resultToReturn = "blocked-clean"

    private var hasStarted = false
    private var startedContinuation: CheckedContinuation<Void, Never>?
    private var released = false
    private var releaseContinuation: CheckedContinuation<Void, Never>?

    /// Suspends until `clean(_:)` has been entered — i.e. the controller is
    /// now sitting in `.cleaning`, blocked on `release()`.
    func waitUntilCleanStarted() async {
        if hasStarted { return }
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            startedContinuation = c
        }
    }

    /// Unblocks a suspended (or not-yet-entered) `clean(_:)` call.
    func release() {
        released = true
        releaseContinuation?.resume()
        releaseContinuation = nil
    }

    func clean(_ transcript: String) async throws -> CleanupResult {
        hasStarted = true
        startedContinuation?.resume()
        startedContinuation = nil
        if !released {
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                releaseContinuation = c
            }
        }
        return CleanupResult(text: resultToReturn)
    }
}

/// Keys per provider. `init(key:)` seeds every provider with the same key —
/// the common case for tests that don't care which provider ran — while
/// `init(keys:)` distinguishes them (e.g. "DeepSeek configured, Claude not").
final class MockKeychain: KeychainReading, @unchecked Sendable {
    var keys: [CloudProvider: String]

    init(key: String? = nil) {
        keys = key.map { k in
            Dictionary(uniqueKeysWithValues: CloudProvider.allCases.map { ($0, k) })
        } ?? [:]
    }
    init(keys: [CloudProvider: String]) { self.keys = keys }

    func apiKey(for provider: CloudProvider) -> String? { keys[provider] }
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

// @unchecked Sendable: same rationale as MockPasteboard's siblings above —
// MockPaster conforms to `KeystrokePasting: Sendable`, so the class must
// satisfy Sendable despite its mutable tracking `var`s. Only ever touched
// from @MainActor test methods.
final class MockPaster: KeystrokePasting, @unchecked Sendable {
    var isTrusted = false
    private(set) var pasteCount = 0
    func paste() { pasteCount += 1 }
}

// @unchecked Sendable: matches this file's other mocks (see MockSpeech above)
// — MockHistory's mutable state is only ever touched from @MainActor test
// methods, so there's no real concurrent access, but the compiler can't
// derive that automatically for a plain class with a mutable stored property.
final class MockHistory: HistoryRecording, @unchecked Sendable {
    private(set) var added: [String] = []
    func add(_ text: String) { added.append(text) }
}

// @unchecked Sendable: matches this file's other mocks — MockUsage's mutable
// state is only ever touched from @MainActor test methods.
final class MockUsage: UsageRecording, @unchecked Sendable {
    private(set) var recorded: [UsageRecord] = []
    func record(_ record: UsageRecord) { recorded.append(record) }
}

// @unchecked Sendable: matches this file's other mocks (see MockSpeech above)
// — MockAppContextReader's mutable state is only ever touched from @MainActor
// test methods, so there's no real concurrent access, but the compiler can't
// derive that automatically for a plain class with mutable stored properties.
final class MockAppContextReader: AppContextReading, @unchecked Sendable {
    var contextToReturn: AppContext?
    private(set) var readCount = 0
    func readContext(allowlist: Set<String>) -> AppContext? { readCount += 1; return contextToReturn }
}

// @unchecked Sendable: matches this file's other mocks — MockMediaPauser
// conforms to `MediaPausing: Sendable`, so the class must satisfy Sendable
// despite its mutable counters. `DictationController` `await`s these from the
// main actor and the methods don't suspend, so they run on the main actor —
// no real concurrent access, but the compiler can't derive that for a plain
// class with mutable stored properties.
final class MockMediaPauser: MediaPausing, @unchecked Sendable {
    private(set) var pauseCount = 0
    private(set) var resumeCount = 0
    func pauseIfPlaying() async { pauseCount += 1 }
    func resumeIfPaused() async { resumeCount += 1 }
}
