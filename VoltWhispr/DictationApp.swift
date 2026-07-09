import SwiftUI

@main
struct DictationApp: App {
    @StateObject private var settings: AppSettings
    @StateObject private var controller: DictationController
    @StateObject private var history: HistoryStore
    private let keychain = KeychainHelper.shared
    private let hotkeyManager = HotkeyManager()
    // @StateObject (not a plain `let`): it's an ObservableObject the UI observes
    // via @ObservedObject, and it owns an NSWorkspace notification observer.
    // SwiftUI may re-init the App value; a plain `let` would spawn a duplicate
    // tracker+observer each time. @StateObject guarantees create-once.
    @StateObject private var frontmostTracker: FrontmostAppTracker
    /// Owns the floating waveform pill shown while recording (nil under XCTest).
    private let recordingIndicator: RecordingIndicator?

    init() {
        let settings = AppSettings()
        let keychain = KeychainHelper.shared
        let history = HistoryStore()
        let engine = SpeechTranscriberEngine(vocabulary: { settings.vocabularyTerms })
        engine.inputDeviceUID = { settings.selectedInputDeviceUID }
        let controller = DictationController(
            engine: engine,
            settings: settings,
            keychain: keychain,
            availability: AppleIntelligenceAvailability(),
            pasteboard: SystemPasteboard(),
            paster: SystemPaster(),
            history: history,
            appContextReader: AXAppContextReader(),
            appleProvider: { options in AppleIntelligenceCleanupService(options: options) },
            claudeProvider: { key, model, options in
                ClaudeCleanupService(apiKey: key, model: model, options: options)
            }
        )
        _settings = StateObject(wrappedValue: settings)
        _controller = StateObject(wrappedValue: controller)
        _history = StateObject(wrappedValue: history)
        _frontmostTracker = StateObject(wrappedValue: FrontmostAppTracker())

        // Register hotkey + request permissions on launch. Skipped when the
        // process is hosting XCTest (TEST_HOST/BUNDLE_LOADER launch the app
        // to run the test bundle), so test runs don't trigger real global
        // hotkey registration or Speech/mic permission prompts.
        let isRunningTests = NSClassFromString("XCTestCase") != nil
        let c = controller
        if !isRunningTests {
            hotkeyManager.register(settings.hotkey)
            hotkeyManager.onHotkey = { Task { @MainActor in await c.toggle() } }
            engine.audioLevelHandler = { level in Task { @MainActor in c.handleAudioLevel(level) } }
            recordingIndicator = RecordingIndicator(controller: controller)
            Task { try? await engine.prepare() }
            Task { @MainActor in
                _ = await c.requestPermissions()
            }
        } else {
            recordingIndicator = nil
        }
    }

    var body: some Scene {
        MenuBarExtra {
            MenuBarView(keychain: keychain, hotkeyManager: hotkeyManager, frontmostTracker: frontmostTracker)
                .environmentObject(controller)
                .environmentObject(settings)
        } label: {
            Image(systemName: controller.isRecording ? "waveform.circle.fill" : "waveform.circle")
        }
        .menuBarExtraStyle(.window)

        Window("Volt Whispr", id: "dashboard") {
            DashboardView()
                .environmentObject(history)
        }
        .defaultSize(width: 720, height: 560)
    }
}
