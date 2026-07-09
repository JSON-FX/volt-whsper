import XCTest
@testable import VoltWhispr

@MainActor
final class DictationControllerTests: XCTestCase {
    private func makeController(
        speech: MockSpeech = MockSpeech(),
        settings: AppSettings = AppSettings(defaults: UserDefaults(suiteName: "ctl.\(UUID().uuidString)")!),
        keychain: MockKeychain = MockKeychain(),
        availability: MockAvailability = MockAvailability(.available),
        // Widened from `MockProvider` to `any CleanupProvider` for Task 9's
        // busy-state-guard fix: `testToggleIgnoredWhileCleaning` needs to
        // pass a `BlockingProvider` here instead. Existing call sites are
        // unaffected — they pass concrete `MockProvider` values, which
        // still convert implicitly to the existential.
        apple: any CleanupProvider = MockProvider(.success("apple-clean")),
        claude: MockProvider = MockProvider(.success("claude-clean")),
        pasteboard: MockPasteboard = MockPasteboard()
    ) -> DictationController {
        DictationController(
            engine: speech, settings: settings, keychain: keychain,
            availability: availability, pasteboard: pasteboard,
            appleProvider: { _ in apple },
            claudeProvider: { _, _, _ in claude }
        )
    }

    func testToggleStartsRecording() async {
        let speech = MockSpeech()
        let c = makeController(speech: speech)
        await c.toggle()
        XCTAssertEqual(c.state, .recording)
        XCTAssertTrue(speech.startCalled)
    }

    func testFullCycleAppleDefaultWritesClipboard() async {
        let apple = MockProvider(.success("Cleaned text."))
        let pb = MockPasteboard()
        let c = makeController(apple: apple, pasteboard: pb)
        await c.toggle()                 // idle -> recording
        await c.toggle()                 // recording -> cleaning -> done
        XCTAssertEqual(apple.receivedTranscript, "hello world")
        XCTAssertEqual(pb.written, "Cleaned text.")
        XCTAssertEqual(c.state, .done(preview: "Cleaned text."))
        XCTAssertEqual(c.lastResult, "Cleaned text.")
    }

    func testFallbackToClaudeWhenAppleUnavailableWithKey() async {
        let claude = MockProvider(.success("via claude"))
        let c = makeController(keychain: MockKeychain(key: "sk-ant"),
                               availability: MockAvailability(.unavailable("off")),
                               claude: claude)
        await c.toggle(); await c.toggle()
        XCTAssertEqual(claude.receivedTranscript, "hello world")
        XCTAssertEqual(c.state, .done(preview: "via claude"))
    }

    func testAppleUnavailableNoKeyErrors() async {
        let c = makeController(keychain: MockKeychain(key: nil),
                               availability: MockAvailability(.unavailable("off")))
        await c.toggle(); await c.toggle()
        guard case .error = c.state else { return XCTFail("expected error, got \(c.state)") }
    }

    func testClaudeEngineWithoutKeyErrors() async {
        let s = AppSettings(defaults: UserDefaults(suiteName: "ctl.\(UUID().uuidString)")!)
        s.engine = .claude
        let c = makeController(settings: s, keychain: MockKeychain(key: nil))
        await c.toggle(); await c.toggle()
        guard case .error = c.state else { return XCTFail("expected error") }
    }

    func testEmptyTranscriptReturnsToIdle() async {
        let speech = MockSpeech(); speech.transcriptToReturn = "   "
        let c = makeController(speech: speech)
        await c.toggle(); await c.toggle()
        XCTAssertEqual(c.state, .idle)
    }

    func testProviderFailureSurfacesError() async {
        let apple = MockProvider(.failure(.apiError("boom")))
        let c = makeController(apple: apple)
        await c.toggle(); await c.toggle()
        guard case .error = c.state else { return XCTFail("expected error") }
    }

    /// When the on-device model fails (e.g. a guardrail false-positive on benign
    /// text) and a Claude key is configured, cleanup falls back to Claude
    /// instead of erroring — the transcript still reaches the clipboard.
    func testAppleFailureFallsBackToClaudeWithKey() async {
        let apple = MockProvider(.failure(.refused))
        let claude = MockProvider(.success("via claude"))
        let pb = MockPasteboard()
        let c = makeController(keychain: MockKeychain(key: "sk-ant"),
                               apple: apple, claude: claude, pasteboard: pb)
        await c.toggle(); await c.toggle()
        XCTAssertEqual(claude.receivedTranscript, "hello world")
        XCTAssertEqual(pb.written, "via claude")
        XCTAssertEqual(c.state, .done(preview: "via claude"))
    }

    /// Recognition failing outright (e.g. macOS Dictation disabled —
    /// kLSRErrorDomain #201) must surface as a visible error state, not a
    /// silent empty-transcript return to idle.
    func testEngineFinishErrorSurfacesError() async {
        let speech = MockSpeech()
        speech.finishError = SpeechTranscriberEngine.EngineError.recognitionFailed("boom")
        let c = makeController(speech: speech)
        await c.toggle(); await c.toggle()
        guard case .error(let message) = c.state else {
            return XCTFail("expected error, got \(c.state)")
        }
        XCTAssertTrue(message.contains("Speech recognition failed"), "message should surface the failure: \(message)")
    }

    /// Guards against the bug where `toggle()`'s hotkey entry point treated
    /// `.cleaning` (cleanup in flight) as "start a new recording": stop
    /// (-> `.cleaning`, cleanup awaiting) then immediately press the hotkey
    /// again used to run a spurious `startRecording()` mid-cleanup, and the
    /// in-flight `stopAndClean()` would then overwrite `.recording` with
    /// `.done` — real state corruption. `toggle()` must ignore presses while
    /// `.cleaning` and only start from `.idle`/`.done`/`.error`.
    func testToggleIgnoredWhileCleaning() async {
        let speech = MockSpeech()
        let blocking = BlockingProvider()
        let c = makeController(speech: speech, apple: blocking)

        await c.toggle()                          // idle -> recording
        XCTAssertEqual(c.state, .recording)
        XCTAssertEqual(speech.startCount, 1)

        let stopTask = Task { await c.toggle() }   // recording -> cleaning; clean() blocks
        await blocking.waitUntilCleanStarted()
        XCTAssertEqual(c.state, .cleaning)

        await c.toggle()                          // hotkey pressed again while busy: must be ignored
        XCTAssertEqual(c.state, .cleaning)
        XCTAssertEqual(speech.startCount, 1)       // no spurious recording started

        blocking.release()
        await stopTask.value
        XCTAssertEqual(c.state, .done(preview: blocking.resultToReturn))
    }
}
