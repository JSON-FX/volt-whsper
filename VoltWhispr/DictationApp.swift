import SwiftUI

@main
struct DictationApp: App {
    @StateObject private var settings: AppSettings
    @StateObject private var controller: DictationController
    @StateObject private var history: HistoryStore
    @StateObject private var usage: UsageStore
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
        let usage = UsageStore()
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
            usage: usage,
            appContextReader: AXAppContextReader(),
            mediaPauser: NowPlayingMediaController(),
            appleProvider: { options in AppleIntelligenceCleanupService(options: options) },
            cloudProvider: { provider, key, model, options in
                provider.cleanupService(apiKey: key, model: model, options: options)
            }
        )
        _settings = StateObject(wrappedValue: settings)
        _controller = StateObject(wrappedValue: controller)
        _history = StateObject(wrappedValue: history)
        _usage = StateObject(wrappedValue: usage)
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
            recordingIndicator = RecordingIndicator(controller: controller, settings: settings)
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
            MenuBarPopoverContent(controller: controller, settings: settings)
        } label: {
            MenuBarLabel(controller: controller)
        }
        .menuBarExtraStyle(.window)

        Window("Volt Whispr", id: "dashboard") {
            DashboardWindowContent(history: history, usage: usage, settings: settings, keychain: keychain,
                                   hotkeyManager: hotkeyManager, frontmostTracker: frontmostTracker)
        }
        .defaultSize(width: 720, height: 560)
    }
}

// Each Scene-builder closure below is a bare call into a small `View` struct
// rather than inline view logic. (Historical note: crashes once blamed on
// these closures were actually delayed fallout from an NSException thrown by
// AVAudioNode.installTapOnBus unwinding through Swift-concurrency frames —
// eliminated at the source when capture moved off AVAudioEngine.inputNode to
// the device-pinned AUHAL in DeviceInputCapture. The extraction is kept
// because it's tidier and keeps observed-state reads inside proper View
// bodies.)

/// The menu-bar icon.
private struct MenuBarLabel: View {
    @ObservedObject var controller: DictationController
    var body: some View {
        Image(systemName: controller.isRecording ? "waveform.circle.fill" : "waveform.circle")
    }
}

/// The `MenuBarExtra` popover's content.
private struct MenuBarPopoverContent: View {
    @ObservedObject var controller: DictationController
    @ObservedObject var settings: AppSettings

    var body: some View {
        MenuBarView()
            .environmentObject(controller)
            .environmentObject(settings)
    }
}

/// The dashboard `Window`'s content.
private struct DashboardWindowContent: View {
    @ObservedObject var history: HistoryStore
    @ObservedObject var usage: UsageStore
    @ObservedObject var settings: AppSettings
    let keychain: KeychainHelper
    let hotkeyManager: HotkeyManager
    @ObservedObject var frontmostTracker: FrontmostAppTracker

    var body: some View {
        DashboardView(keychain: keychain, hotkeyManager: hotkeyManager, frontmostTracker: frontmostTracker)
            .environmentObject(history)
            .environmentObject(usage)
            .environmentObject(settings)
    }
}
