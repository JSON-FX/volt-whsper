import SwiftUI

@main
struct DictationApp: App {
    @StateObject private var settings: AppSettings
    @StateObject private var controller: DictationController
    private let keychain = KeychainHelper.shared
    private let hotkeyManager = HotkeyManager()

    init() {
        let settings = AppSettings()
        let keychain = KeychainHelper.shared
        let engine = SpeechDictationEngine()
        let controller = DictationController(
            engine: engine,
            settings: settings,
            keychain: keychain,
            availability: AppleIntelligenceAvailability(),
            pasteboard: SystemPasteboard(),
            appleProvider: { AppleIntelligenceCleanupService() },
            claudeProvider: { key, model in ClaudeCleanupService(apiKey: key, model: model) }
        )
        _settings = StateObject(wrappedValue: settings)
        _controller = StateObject(wrappedValue: controller)

        // Register hotkey + request permissions on launch. Skipped when the
        // process is hosting XCTest (TEST_HOST/BUNDLE_LOADER launch the app
        // to run the test bundle), so test runs don't trigger real global
        // hotkey registration or Speech/mic permission prompts.
        let isRunningTests = NSClassFromString("XCTestCase") != nil
        let c = controller
        if !isRunningTests {
            hotkeyManager.register(settings.hotkey)
            hotkeyManager.onHotkey = { Task { @MainActor in await c.toggle() } }
            Task { @MainActor in _ = await c.requestPermissions() }
        }
    }

    var body: some Scene {
        MenuBarExtra {
            MenuBarView(keychain: keychain, hotkeyManager: hotkeyManager)
                .environmentObject(controller)
                .environmentObject(settings)
        } label: {
            Image(systemName: controller.isRecording ? "waveform.circle.fill" : "waveform.circle")
        }
        .menuBarExtraStyle(.window)
    }
}
