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
        cloud: MockProvider = MockProvider(.success("cloud-clean")),
        pasteboard: MockPasteboard = MockPasteboard(),
        paster: MockPaster = MockPaster(),
        history: HistoryRecording = MockHistory(),
        usage: UsageRecording = MockUsage(),
        appContextReader: AppContextReading = MockAppContextReader(),
        mediaPauser: MockMediaPauser = MockMediaPauser()
    ) -> DictationController {
        DictationController(
            engine: speech, settings: settings, keychain: keychain,
            availability: availability, pasteboard: pasteboard, paster: paster,
            history: history, usage: usage, appContextReader: appContextReader,
            mediaPauser: mediaPauser,
            appleProvider: { _ in apple },
            cloudProvider: { _, _, _, _ in cloud }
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
                               cloud: claude)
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
        s.engine = .cloud(.claude)
        let c = makeController(settings: s, keychain: MockKeychain(key: nil))
        await c.toggle(); await c.toggle()
        guard case .error = c.state else { return XCTFail("expected error") }
    }

    // MARK: - Provider selection & fallback

    /// Selecting the DeepSeek engine must route to DeepSeek — with DeepSeek's
    /// own key and its own selected model, not Claude's.
    func testDeepSeekEngineUsesDeepSeekKeyAndModel() async {
        let s = settings()
        s.engine = .cloud(.deepseek)
        s.setModelID("deepseek-v4-pro", for: .deepseek)
        s.setModelID("claude-opus-4-8", for: .claude)

        var seen: (CloudProvider, String, String)?
        let provider = MockProvider(.success("via deepseek"))
        let c = DictationController(
            engine: MockSpeech(), settings: s,
            keychain: MockKeychain(keys: [.claude: "sk-ant", .deepseek: "sk-ds"]),
            availability: MockAvailability(.available), pasteboard: MockPasteboard(),
            paster: MockPaster(), history: MockHistory(), usage: MockUsage(),
            appContextReader: MockAppContextReader(), mediaPauser: MockMediaPauser(),
            appleProvider: { _ in MockProvider(.success("apple")) },
            cloudProvider: { p, key, model, _ in seen = (p, key, model); return provider })

        await c.toggle(); await c.toggle()
        XCTAssertEqual(seen?.0, .deepseek)
        XCTAssertEqual(seen?.1, "sk-ds")
        XCTAssertEqual(seen?.2, "deepseek-v4-pro")
        XCTAssertEqual(c.state, .done(preview: "via deepseek"))
    }

    /// The fallback target is the configured provider, not a hard-coded Claude.
    func testAppleFallbackHonoursConfiguredProvider() async {
        let s = settings()
        s.fallbackProvider = .deepseek

        var seen: CloudProvider?
        let fallback = MockProvider(.success("via deepseek"))
        let c = DictationController(
            engine: MockSpeech(), settings: s,
            keychain: MockKeychain(keys: [.claude: "sk-ant", .deepseek: "sk-ds"]),
            availability: MockAvailability(.unavailable("off")), pasteboard: MockPasteboard(),
            paster: MockPaster(), history: MockHistory(), usage: MockUsage(),
            appContextReader: MockAppContextReader(), mediaPauser: MockMediaPauser(),
            appleProvider: { _ in MockProvider(.failure(.refused)) },
            cloudProvider: { p, _, _, _ in seen = p; return fallback })

        await c.toggle(); await c.toggle()
        XCTAssertEqual(seen, .deepseek)
        XCTAssertEqual(c.state, .done(preview: "via deepseek"))
    }

    /// Fallback set to "None" surfaces the on-device error instead of silently
    /// spending money at a cloud provider.
    func testNoFallbackProviderSurfacesErrorEvenWithKeysSaved() async {
        let s = settings()
        s.fallbackProvider = nil
        let cloud = MockProvider(.success("should not run"))
        let c = makeController(settings: s,
                               keychain: MockKeychain(key: "sk-ant"),
                               availability: MockAvailability(.unavailable("off")),
                               cloud: cloud)
        await c.toggle(); await c.toggle()
        guard case .error = c.state else { return XCTFail("expected error, got \(c.state)") }
        XCTAssertNil(cloud.receivedTranscript)
    }

    /// Fallback configured but that provider has no key: fall through to the
    /// error rather than calling it with an empty key.
    func testFallbackWithoutKeyForThatProviderErrors() async {
        let s = settings()
        s.fallbackProvider = .deepseek
        let cloud = MockProvider(.success("should not run"))
        let c = makeController(settings: s,
                               keychain: MockKeychain(keys: [.claude: "sk-ant"]),
                               availability: MockAvailability(.unavailable("off")),
                               cloud: cloud)
        await c.toggle(); await c.toggle()
        guard case .error = c.state else { return XCTFail("expected error, got \(c.state)") }
        XCTAssertNil(cloud.receivedTranscript)
    }

    private func settings() -> AppSettings {
        AppSettings(defaults: UserDefaults(suiteName: "ctl.\(UUID().uuidString)")!)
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
                               apple: apple, cloud: claude, pasteboard: pb)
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

    /// Auto-paste on + Accessibility granted: cleanup synthesizes a ⌘V paste
    /// in addition to writing the clipboard, and `didAutoPaste` reflects it.
    func testAutoPastePastesWhenEnabledAndTrusted() async {
        let s = AppSettings(defaults: UserDefaults(suiteName: "ap.\(UUID().uuidString)")!)
        s.autoPaste = true
        let paster = MockPaster()
        paster.isTrusted = true
        let c = makeController(settings: s, paster: paster)
        await c.toggle(); await c.toggle()
        XCTAssertEqual(paster.pasteCount, 1)
        XCTAssertTrue(c.didAutoPaste)
    }

    /// Auto-paste off: even with Accessibility granted, cleanup only writes
    /// the clipboard — no synthesized keystroke.
    func testAutoPasteSkippedWhenDisabled() async {
        let s = AppSettings(defaults: UserDefaults(suiteName: "ap.\(UUID().uuidString)")!)
        s.autoPaste = false
        let paster = MockPaster()
        paster.isTrusted = true
        let c = makeController(settings: s, paster: paster)
        await c.toggle(); await c.toggle()
        XCTAssertEqual(paster.pasteCount, 0)
        XCTAssertFalse(c.didAutoPaste)
    }

    /// Auto-paste on but Accessibility not granted: must not attempt the
    /// keystroke (it would silently no-op at best) — clipboard-only fallback.
    func testAutoPasteSkippedWhenNotTrusted() async {
        let s = AppSettings(defaults: UserDefaults(suiteName: "ap.\(UUID().uuidString)")!)
        s.autoPaste = true
        let paster = MockPaster()
        paster.isTrusted = false
        let c = makeController(settings: s, paster: paster)
        await c.toggle(); await c.toggle()
        XCTAssertEqual(paster.pasteCount, 0)
        XCTAssertFalse(c.didAutoPaste)
    }

    /// A successful cleanup records the *cleaned* text (not the raw
    /// transcript) in history.
    func testSuccessfulCleanupRecordsHistory() async {
        let apple = MockProvider(.success("Cleaned text."))
        let history = MockHistory()
        let c = makeController(apple: apple, history: history)
        await c.toggle(); await c.toggle()
        XCTAssertEqual(history.added, ["Cleaned text."])
    }

    /// An empty transcript returns to `.idle` without reaching cleanup, so
    /// nothing should be recorded.
    func testEmptyTranscriptDoesNotRecordHistory() async {
        let speech = MockSpeech(); speech.transcriptToReturn = "   "
        let history = MockHistory()
        let c = makeController(speech: speech, history: history)
        await c.toggle(); await c.toggle()
        XCTAssertTrue(history.added.isEmpty)
    }

    /// When `appContextEnabled` is on, cleanup reads app context exactly once
    /// and threads the result into `CleanupOptions` passed to the provider.
    func testAppContextReadAndThreadedWhenEnabled() async {
        let ctx = AppContext(appName: "Slack", bundleID: "com.tinyspeck.slackmacgap",
                             focusedText: "d", surroundingText: "t")
        let reader = MockAppContextReader(); reader.contextToReturn = ctx
        let s = AppSettings(defaults: UserDefaults(suiteName: "ac.\(UUID().uuidString)")!)
        s.appContextEnabled = true
        var captured: CleanupOptions?
        let apple = MockProvider(.success("cleaned"))
        let c = DictationController(
            engine: MockSpeech(), settings: s, keychain: MockKeychain(),
            availability: MockAvailability(.available), pasteboard: MockPasteboard(),
            paster: MockPaster(), history: MockHistory(), usage: MockUsage(),
            appContextReader: reader,
            mediaPauser: MockMediaPauser(),
            appleProvider: { opts in captured = opts; return apple },
            cloudProvider: { _, _, _, _ in apple })
        await c.toggle(); await c.toggle()
        XCTAssertEqual(reader.readCount, 1)
        XCTAssertEqual(captured?.appContext, ctx)
    }

    // MARK: - Usage recording

    /// A Claude cleanup records one usage entry with the model, token counts,
    /// and frozen cost. Haiku 4.5 is $1/MTok in + $5/MTok out, so 1M+1M = $6.
    func testClaudeCleanupRecordsUsageWithCost() async {
        let s = AppSettings(defaults: UserDefaults(suiteName: "u.\(UUID().uuidString)")!)
        s.engine = .cloud(.claude)
        s.setModelID("claude-haiku-4-5", for: .claude)
        let claude = MockProvider(.success("clean"),
                                  usage: TokenUsage(inputTokens: 1_000_000, outputTokens: 1_000_000))
        let usage = MockUsage()
        let c = makeController(settings: s, keychain: MockKeychain(key: "sk-ant"),
                               cloud: claude, usage: usage)
        await c.toggle(); await c.toggle()
        XCTAssertEqual(usage.recorded.count, 1)
        let r = usage.recorded.first
        XCTAssertEqual(r?.modelID, "claude-haiku-4-5")
        XCTAssertEqual(r?.inputTokens, 1_000_000)
        XCTAssertEqual(r?.outputTokens, 1_000_000)
        XCTAssertEqual(r?.costUSD ?? -1, 6.0, accuracy: 0.0001)
    }

    /// A DeepSeek cleanup records the provider, the cache-hit split, and a cost
    /// that reflects the discounted cached rate.
    func testDeepSeekCleanupRecordsProviderAndCacheSplit() async {
        let s = settings()
        s.engine = .cloud(.deepseek)
        s.setModelID("deepseek-v4-flash", for: .deepseek)
        let cloud = MockProvider(.success("clean"),
                                 usage: TokenUsage(inputTokens: 1_000_000,
                                                   cachedInputTokens: 960_000,
                                                   outputTokens: 0))
        let usage = MockUsage()
        let c = makeController(settings: s,
                               keychain: MockKeychain(keys: [.deepseek: "sk-ds"]),
                               cloud: cloud, usage: usage)
        await c.toggle(); await c.toggle()

        XCTAssertEqual(usage.recorded.count, 1)
        let r = usage.recorded.first
        XCTAssertEqual(r?.providerID, "deepseek")
        XCTAssertEqual(r?.modelID, "deepseek-v4-flash")
        XCTAssertEqual(r?.cachedInputTokens, 960_000)
        // 40k miss @ $0.14/MTok + 960k hit @ $0.0028/MTok
        XCTAssertEqual(r?.costUSD ?? -1, 0.04 * 0.14 + 0.96 * 0.0028, accuracy: 1e-9)
    }

    /// On-device Apple Intelligence cleanup is free — no usage recorded.
    func testAppleCleanupRecordsNoUsage() async {
        let apple = MockProvider(.success("clean"))   // usage nil
        let usage = MockUsage()
        let c = makeController(apple: apple, usage: usage)
        await c.toggle(); await c.toggle()
        XCTAssertTrue(usage.recorded.isEmpty)
    }

    /// When Apple fails and cleanup falls back to Claude, the Claude usage is
    /// still recorded (the fallback path funnels through the same recorder).
    func testAppleFallbackToClaudeRecordsUsage() async {
        let apple = MockProvider(.failure(.refused))
        let claude = MockProvider(.success("via claude"),
                                  usage: TokenUsage(inputTokens: 500, outputTokens: 200))
        let usage = MockUsage()
        let c = makeController(keychain: MockKeychain(key: "sk-ant"),
                               apple: apple, cloud: claude, usage: usage)
        await c.toggle(); await c.toggle()
        XCTAssertEqual(usage.recorded.count, 1)
        XCTAssertEqual(usage.recorded.first?.outputTokens, 200)
    }

    /// When `appContextEnabled` is off, cleanup must not read app context at
    /// all (no AX traversal cost, no risk of leaking on-screen text).
    func testAppContextSkippedWhenDisabled() async {
        let reader = MockAppContextReader()
        reader.contextToReturn = AppContext(appName: "X", bundleID: "b", focusedText: "f", surroundingText: "s")
        let s = AppSettings(defaults: UserDefaults(suiteName: "ac.\(UUID().uuidString)")!)
        s.appContextEnabled = false
        let c = makeController(settings: s, appContextReader: reader)
        await c.toggle(); await c.toggle()
        XCTAssertEqual(reader.readCount, 0)
    }

    // MARK: - Media pause/resume

    /// Starting a recording with the setting on pauses media exactly once.
    func testStartPausesMediaWhenEnabled() async {
        let mp = MockMediaPauser()
        let c = makeController(mediaPauser: mp)   // default settings: pauseMedia on
        await c.toggle()                          // idle -> recording
        XCTAssertEqual(mp.pauseCount, 1)
    }

    /// With the setting off, starting a recording never touches media.
    func testStartDoesNotPauseMediaWhenDisabled() async {
        let s = AppSettings(defaults: UserDefaults(suiteName: "pm.\(UUID().uuidString)")!)
        s.pauseMediaWhileRecording = false
        let mp = MockMediaPauser()
        let c = makeController(settings: s, mediaPauser: mp)
        await c.toggle()
        XCTAssertEqual(mp.pauseCount, 0)
    }

    /// Stopping (the normal clean path) resumes media.
    func testStopResumesMedia() async {
        let mp = MockMediaPauser()
        let c = makeController(mediaPauser: mp)
        await c.toggle(); await c.toggle()        // record -> stop+clean
        XCTAssertEqual(mp.resumeCount, 1)
    }

    /// Cancelling (the pill's ✕) resumes media.
    func testCancelResumesMedia() async {
        let mp = MockMediaPauser()
        let c = makeController(mediaPauser: mp)
        await c.toggle()                          // recording
        await c.cancelRecording()
        XCTAssertEqual(mp.resumeCount, 1)
    }

    /// A finish/recognition error still resumes media (restore on every exit).
    func testResumeOnFinishError() async {
        let speech = MockSpeech()
        speech.finishError = SpeechTranscriberEngine.EngineError.recognitionFailed("boom")
        let mp = MockMediaPauser()
        let c = makeController(speech: speech, mediaPauser: mp)
        await c.toggle(); await c.toggle()
        XCTAssertEqual(mp.resumeCount, 1)
        guard case .error = c.state else { return XCTFail("expected error") }
    }

    /// Resume is NOT gated by the setting's current value: if the user turns the
    /// setting off mid-recording, stopping still restores what was paused.
    func testResumeFiresEvenIfSettingTurnedOffMidRecording() async {
        let s = AppSettings(defaults: UserDefaults(suiteName: "pm.\(UUID().uuidString)")!)
        let mp = MockMediaPauser()
        let c = makeController(settings: s, mediaPauser: mp)
        await c.toggle()                          // pause (setting on)
        s.pauseMediaWhileRecording = false        // user flips it off
        await c.toggle()                          // stop
        XCTAssertEqual(mp.resumeCount, 1)
    }
}
