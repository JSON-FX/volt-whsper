import Foundation

@MainActor
final class DictationController: ObservableObject {
    enum State: Equatable {
        case idle
        case recording
        case cleaning
        case done(preview: String)
        case error(String)
    }

    @Published private(set) var state: State = .idle
    @Published private(set) var lastResult: String = ""
    /// Whether the most recent successful cleanup was auto-pasted (⌘V) into
    /// the frontmost app, vs. only copied to the clipboard (auto-paste off,
    /// or Accessibility permission not granted).
    @Published private(set) var didAutoPaste = false

    /// When the current recording started, for the pill's elapsed timer. Set at
    /// each `startRecording()`; only read while `state == .recording`.
    @Published private(set) var recordingStartedAt: Date?

    /// Rolling window of recent normalized 0...1 mic levels (oldest → newest),
    /// driving the live waveform shown while recording.
    static let waveformSampleCount = 44
    @Published private(set) var audioLevels: [Float] =
        Array(repeating: 0, count: DictationController.waveformSampleCount)

    private let engine: SpeechDictating
    private let settings: AppSettings
    private let keychain: KeychainReading
    private let availability: AppleIntelligenceAvailabilityChecking
    private let pasteboard: PasteboardWriting
    private let paster: KeystrokePasting
    private let history: HistoryRecording
    private let usage: UsageRecording
    private let appContextReader: AppContextReading
    private let mediaPauser: MediaPausing
    private let appleProvider: (_ options: CleanupOptions) -> CleanupProvider
    private let cloudProvider: (_ provider: CloudProvider, _ apiKey: String, _ model: String,
                                _ options: CleanupOptions) -> CleanupProvider

    init(engine: SpeechDictating,
         settings: AppSettings,
         keychain: KeychainReading,
         availability: AppleIntelligenceAvailabilityChecking,
         pasteboard: PasteboardWriting,
         paster: KeystrokePasting,
         history: HistoryRecording,
         usage: UsageRecording,
         appContextReader: AppContextReading,
         mediaPauser: MediaPausing,
         appleProvider: @escaping (_ options: CleanupOptions) -> CleanupProvider,
         cloudProvider: @escaping (_ provider: CloudProvider, _ apiKey: String, _ model: String,
                                   _ options: CleanupOptions) -> CleanupProvider) {
        self.engine = engine
        self.settings = settings
        self.keychain = keychain
        self.availability = availability
        self.pasteboard = pasteboard
        self.paster = paster
        self.history = history
        self.usage = usage
        self.appContextReader = appContextReader
        self.mediaPauser = mediaPauser
        self.appleProvider = appleProvider
        self.cloudProvider = cloudProvider
    }

    var isRecording: Bool { state == .recording }

    /// Hotkey entry point: start recording if idle, otherwise stop + clean.
    func toggle() async {
        switch state {
        case .recording:
            await stopAndClean()
        case .cleaning:
            break   // busy: ignore hotkey presses while cleanup is in flight
        case .idle, .done, .error:
            await startRecording()
        }
    }

    func requestPermissions() async -> Bool { await engine.requestPermissions() }

    /// Feed a new mic level (from the engine, hopped to the main actor). Applied
    /// only while recording so the waveform reflects the live capture.
    func handleAudioLevel(_ level: Float) {
        guard case .recording = state else { return }
        var levels = audioLevels
        levels.removeFirst()
        levels.append(level)
        audioLevels = levels
    }

    private func resetAudioLevels() {
        audioLevels = Array(repeating: 0, count: Self.waveformSampleCount)
    }

    /// Stop recording and discard the transcript without cleanup (the pill's ✕).
    func cancelRecording() async {
        guard case .recording = state else { return }
        _ = try? await engine.finishRecording()
        await mediaPauser.resumeIfPaused()
        resetAudioLevels()
        state = .idle
    }

    private func startRecording() async {
        resetAudioLevels()
        didAutoPaste = false
        do {
            try engine.startRecording()
            recordingStartedAt = Date()
            state = .recording
        } catch {
            state = .error(message(for: error))
            return
        }
        // Capture is already running (state set synchronously above), so awaiting
        // the pause here can't delay it — worst case a fraction of a second of
        // music bleeds into the very start, which cleanup absorbs.
        if settings.pauseMediaWhileRecording {
            await mediaPauser.pauseIfPlaying()
        }
    }

    private func stopAndClean() async {
        // Set .cleaning synchronously, before the first `await` below, so a
        // second near-simultaneous toggle() (e.g. a double-firing hotkey)
        // observes .cleaning — not .recording — and is ignored by the
        // `case .cleaning: break` guard in toggle(), instead of racing this
        // call into a second concurrent finishRecording() on the same engine.
        state = .cleaning
        let transcript: String
        do {
            transcript = try await engine.finishRecording()
        } catch {
            await mediaPauser.resumeIfPaused()
            state = .error(message(for: error))
            return
        }
        await mediaPauser.resumeIfPaused()
        guard !transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            state = .idle
            return
        }
        do {
            let cleaned = try await cleanup(transcript)
            lastResult = cleaned
            pasteboard.write(cleaned)
            var pasted = false
            if settings.autoPaste, paster.isTrusted {
                try? await Task.sleep(nanoseconds: 50_000_000)  // let the clipboard settle before ⌘V
                paster.paste()
                pasted = true
            }
            didAutoPaste = pasted
            history.add(cleaned)
            state = .done(preview: cleaned)
            scheduleReturnToIdle()
        } catch {
            state = .error(message(for: error))
        }
    }

    /// Run cleanup for the configured engine, with graceful fallback: if the
    /// on-device model fails (most often a guardrail false-positive on benign
    /// text) and the configured fallback provider has a key, retry there rather
    /// than failing outright.
    private func cleanup(_ transcript: String) async throws -> String {
        let appContext = settings.appContextEnabled
            ? appContextReader.readContext(allowlist: settings.appContextAllowlist)
            : nil
        let options = CleanupOptions(vocabulary: settings.vocabularyTerms,
                                     style: settings.cleanupStyle,
                                     appContext: appContext)
        switch settings.engine {
        case .appleIntelligence:
            switch availability.check() {
            case .available:
                do {
                    // On-device: free, so no usage is recorded.
                    return try await appleProvider(options).clean(transcript).text
                } catch {
                    guard let fallback = configuredFallback() else { throw error }
                    return try await cleanWithCloud(fallback.provider, fallback.key, options, transcript)
                }
            case .unavailable(let reason):
                if let fallback = configuredFallback() {
                    return try await cleanWithCloud(fallback.provider, fallback.key, options, transcript)
                }
                throw CleanupError.appleIntelligenceUnavailable(reason: reason)
            }
        case .cloud(let provider):
            guard let key = keychain.apiKey(for: provider), !key.isEmpty else {
                throw CleanupError.missingAPIKey
            }
            return try await cleanWithCloud(provider, key, options, transcript)
        }
    }

    /// The provider to fall back to when on-device cleanup can't run, or `nil`
    /// if the user turned fallback off or that provider has no key saved.
    private func configuredFallback() -> (provider: CloudProvider, key: String)? {
        guard let provider = settings.fallbackProvider,
              let key = keychain.apiKey(for: provider), !key.isEmpty else { return nil }
        return (provider, key)
    }

    /// Run cleanup on a metered provider and record its token usage (with the
    /// cost frozen at this moment) before returning the cleaned text. Every
    /// cloud path — a selected cloud engine and both Apple-Intelligence
    /// fallbacks — funnels through here so recording can't be forgotten at a
    /// call site.
    private func cleanWithCloud(_ provider: CloudProvider,
                                _ key: String,
                                _ options: CleanupOptions,
                                _ transcript: String) async throws -> String {
        let model = settings.modelID(for: provider)
        let result = try await cloudProvider(provider, key, model, options).clean(transcript)
        if let u = result.usage {
            let now = Date()
            usage.record(UsageRecord(
                date: now,
                providerID: provider.rawValue,
                modelID: model,
                inputTokens: u.inputTokens,
                cachedInputTokens: u.cachedInputTokens,
                outputTokens: u.outputTokens,
                costUSD: ModelPricing.cost(modelID: model,
                                           inputTokens: u.inputTokens,
                                           cachedInputTokens: u.cachedInputTokens,
                                           outputTokens: u.outputTokens,
                                           on: now)
            ))
        }
        return result.text
    }

    private func scheduleReturnToIdle() {
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            if case .done = state { state = .idle }
        }
    }

    private func message(for error: Error) -> String {
        switch error {
        case CleanupError.appleIntelligenceUnavailable:
            return "Apple Intelligence is unavailable. Enable it in System Settings, or set a fallback provider and add its API key."
        case CleanupError.missingAPIKey:
            return "No \(settings.engine.displayName) API key set. Add one in Settings."
        case CleanupError.refused:
            return "The cleanup model declined this text (a content-filter false-positive). Add a cloud provider's API key for reliable results, or rephrase and try again."
        case CleanupError.network(let m):
            return "Network error: \(m)"
        case CleanupError.apiError(let m):
            return "API error: \(m)"
        case SpeechTranscriberEngine.EngineError.notAvailable:
            return "On-device speech recognition isn't available on this Mac."
        case SpeechTranscriberEngine.EngineError.notReady:
            return "The speech model is still preparing — try again in a moment."
        case SpeechTranscriberEngine.EngineError.localeUnsupported:
            return "Speech recognition for this language isn't supported."
        case SpeechTranscriberEngine.EngineError.modelDownloadFailed(let m):
            return "The speech model couldn't be downloaded — check your connection and try again. (\(m))"
        case SpeechTranscriberEngine.EngineError.recognitionFailed(let m):
            return "Speech recognition failed: \(m)"
        default:
            return "Something went wrong: \(error.localizedDescription)"
        }
    }
}
