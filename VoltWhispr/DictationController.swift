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

    private let engine: SpeechDictating
    private let settings: AppSettings
    private let keychain: KeychainReading
    private let availability: AppleIntelligenceAvailabilityChecking
    private let pasteboard: PasteboardWriting
    private let appleProvider: () -> CleanupProvider
    private let claudeProvider: (_ apiKey: String, _ model: String) -> CleanupProvider

    init(engine: SpeechDictating,
         settings: AppSettings,
         keychain: KeychainReading,
         availability: AppleIntelligenceAvailabilityChecking,
         pasteboard: PasteboardWriting,
         appleProvider: @escaping () -> CleanupProvider,
         claudeProvider: @escaping (String, String) -> CleanupProvider) {
        self.engine = engine
        self.settings = settings
        self.keychain = keychain
        self.availability = availability
        self.pasteboard = pasteboard
        self.appleProvider = appleProvider
        self.claudeProvider = claudeProvider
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
            startRecording()
        }
    }

    func requestPermissions() async -> Bool { await engine.requestPermissions() }

    private func startRecording() {
        do {
            try engine.startRecording()
            state = .recording
        } catch {
            state = .error(message(for: error))
        }
    }

    private func stopAndClean() async {
        let transcript = await engine.finishRecording()
        guard !transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            state = .idle
            return
        }
        state = .cleaning
        do {
            let provider = try selectProvider()
            let cleaned = try await provider.clean(transcript)
            lastResult = cleaned
            pasteboard.write(cleaned)
            state = .done(preview: cleaned)
            scheduleReturnToIdle()
        } catch {
            state = .error(message(for: error))
        }
    }

    private func selectProvider() throws -> CleanupProvider {
        switch settings.engine {
        case .appleIntelligence:
            switch availability.check() {
            case .available:
                return appleProvider()
            case .unavailable(let reason):
                if let key = keychain.readAPIKey(), !key.isEmpty {
                    return claudeProvider(key, settings.claudeModelID)
                }
                throw CleanupError.appleIntelligenceUnavailable(reason: reason)
            }
        case .claude:
            if let key = keychain.readAPIKey(), !key.isEmpty {
                return claudeProvider(key, settings.claudeModelID)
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
            return "The model refused this request. Try a different model."
        case CleanupError.network(let m):
            return "Network error: \(m)"
        case CleanupError.apiError(let m):
            return "API error: \(m)"
        case SpeechDictationEngine.EngineError.onDeviceUnavailable:
            return "On-device speech recognition is unavailable on this Mac."
        case SpeechDictationEngine.EngineError.recognizerUnavailable:
            return "Speech recognizer is unavailable."
        default:
            return "Something went wrong: \(error.localizedDescription)"
        }
    }
}
