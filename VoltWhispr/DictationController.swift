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
    private let appleProvider: (_ vocabulary: [String]) -> CleanupProvider
    private let claudeProvider: (_ apiKey: String, _ model: String, _ vocabulary: [String]) -> CleanupProvider

    init(engine: SpeechDictating,
         settings: AppSettings,
         keychain: KeychainReading,
         availability: AppleIntelligenceAvailabilityChecking,
         pasteboard: PasteboardWriting,
         paster: KeystrokePasting,
         history: HistoryRecording,
         appleProvider: @escaping (_ vocabulary: [String]) -> CleanupProvider,
         claudeProvider: @escaping (_ apiKey: String, _ model: String, _ vocabulary: [String]) -> CleanupProvider) {
        self.engine = engine
        self.settings = settings
        self.keychain = keychain
        self.availability = availability
        self.pasteboard = pasteboard
        self.paster = paster
        self.history = history
        self.appleProvider = appleProvider
        self.claudeProvider = claudeProvider
    }

    var isRecording: Bool { state == .recording }

    /// Hotkey entry point: start recording if idle, otherwise stop + clean.
    func toggle() async {
        AppLog.trace("toggle() entered; state=\(String(describing: self.state))")
        switch state {
        case .recording:
            await stopAndClean()
        case .cleaning:
            break   // busy: ignore hotkey presses while cleanup is in flight
        case .idle, .done, .error:
            startRecording()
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
        AppLog.trace("cancelRecording()")
        _ = try? await engine.finishRecording()
        resetAudioLevels()
        state = .idle
    }

    private func startRecording() {
        AppLog.trace("startRecording(): calling engine")
        resetAudioLevels()
        didAutoPaste = false
        do {
            try engine.startRecording()
            state = .recording
            AppLog.trace("state -> recording")
        } catch {
            AppLog.trace("startRecording threw: \(String(describing: error))")
            state = .error(message(for: error))
        }
    }

    private func stopAndClean() async {
        // Set .cleaning synchronously, before the first `await` below, so a
        // second near-simultaneous toggle() (e.g. a double-firing hotkey)
        // observes .cleaning — not .recording — and is ignored by the
        // `case .cleaning: break` guard in toggle(), instead of racing this
        // call into a second concurrent finishRecording() on the same engine.
        state = .cleaning
        AppLog.trace("stopAndClean: awaiting finishRecording()")
        let transcript: String
        do {
            transcript = try await engine.finishRecording()
        } catch {
            AppLog.trace("finishRecording threw: \(String(describing: error))")
            state = .error(message(for: error))
            return
        }
        AppLog.trace("finishRecording returned; len=\(transcript.count) text=\"\(transcript)\"")
        guard !transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            AppLog.trace("empty transcript -> idle")
            state = .idle
            return
        }
        do {
            let cleaned = try await cleanup(transcript)
            AppLog.trace("clean() returned; len=\(cleaned.count) text=\"\(cleaned.prefix(80))\"")
            lastResult = cleaned
            pasteboard.write(cleaned)
            var pasted = false
            if settings.autoPaste, paster.isTrusted {
                try? await Task.sleep(nanoseconds: 50_000_000)  // let the clipboard settle before ⌘V
                paster.paste()
                pasted = true
                AppLog.trace("auto-pasted via ⌘V")
            }
            didAutoPaste = pasted
            history.add(cleaned)
            state = .done(preview: cleaned)
            scheduleReturnToIdle()
        } catch {
            AppLog.trace("cleanup error: \(String(describing: error))")
            state = .error(message(for: error))
        }
    }

    /// Run cleanup for the configured engine, with graceful fallback: if the
    /// on-device model fails (most often a guardrail false-positive on benign
    /// text) and a Claude key is configured, retry with Claude rather than
    /// failing outright.
    private func cleanup(_ transcript: String) async throws -> String {
        switch settings.engine {
        case .appleIntelligence:
            switch availability.check() {
            case .available:
                do {
                    AppLog.trace("cleanup via Apple Intelligence")
                    return try await appleProvider(settings.vocabularyTerms).clean(transcript)
                } catch {
                    guard let key = keychain.readAPIKey(), !key.isEmpty else { throw error }
                    AppLog.trace("Apple cleanup failed (\(String(describing: error))); falling back to Claude")
                    return try await claudeProvider(key, settings.claudeModelID, settings.vocabularyTerms).clean(transcript)
                }
            case .unavailable(let reason):
                if let key = keychain.readAPIKey(), !key.isEmpty {
                    return try await claudeProvider(key, settings.claudeModelID, settings.vocabularyTerms).clean(transcript)
                }
                throw CleanupError.appleIntelligenceUnavailable(reason: reason)
            }
        case .claude:
            if let key = keychain.readAPIKey(), !key.isEmpty {
                return try await claudeProvider(key, settings.claudeModelID, settings.vocabularyTerms).clean(transcript)
            }
            throw CleanupError.missingAPIKey
        }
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
            return "Apple Intelligence is unavailable. Enable it in System Settings or add a Claude API key."
        case CleanupError.missingAPIKey:
            return "No Claude API key set. Add one in Settings."
        case CleanupError.refused:
            return "The cleanup model declined this text (a content-filter false-positive). Add a Claude API key for reliable results, or rephrase and try again."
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
