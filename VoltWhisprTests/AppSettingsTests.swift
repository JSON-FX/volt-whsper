import XCTest
import Carbon.HIToolbox
@testable import VoltWhispr

@MainActor
final class AppSettingsTests: XCTestCase {
    private func makeDefaults() -> UserDefaults {
        let suite = "tests.\(UUID().uuidString)"
        let d = UserDefaults(suiteName: suite)!
        addTeardownBlock { d.removePersistentDomain(forName: suite) }
        return d
    }

    func testDefaults() {
        let s = AppSettings(defaults: makeDefaults())
        XCTAssertEqual(s.engine, .appleIntelligence)
        XCTAssertEqual(s.modelID(for: .claude), "claude-haiku-4-5")
        XCTAssertEqual(s.modelID(for: .deepseek), "deepseek-v4-flash")
        // Preserves the unconditional Claude fallback of pre-DeepSeek builds.
        XCTAssertEqual(s.fallbackProvider, .claude)
        XCTAssertEqual(s.hotkey, HotkeyConfig.defaultConfig)
        XCTAssertEqual(s.hotkey.keyCode, UInt32(kVK_Space))
        XCTAssertEqual(s.hotkey.modifiers, UInt32(controlKey | optionKey))
        XCTAssertEqual(s.cleanupStyle, .faithful)
        XCTAssertEqual(s.recordingPosition, .top)
        XCTAssertTrue(s.pauseMediaWhileRecording)   // default on
    }

    func testRecordingPositionPersists() {
        let d = makeDefaults()
        AppSettings(defaults: d).recordingPosition = .bottom
        XCTAssertEqual(AppSettings(defaults: d).recordingPosition, .bottom)
    }

    func testEnginePersists() {
        let d = makeDefaults()
        AppSettings(defaults: d).engine = .cloud(.deepseek)
        XCTAssertEqual(AppSettings(defaults: d).engine, .cloud(.deepseek))
    }

    /// A cloud engine persists as the bare provider rawValue, which is what the
    /// single-provider build wrote for Claude — that string equality is the
    /// whole migration, so assert it directly.
    func testCloudEngineStoresBareProviderRawValue() {
        XCTAssertEqual(CleanupEngine.cloud(.claude).storedValue, "claude")
        XCTAssertEqual(CleanupEngine.appleIntelligence.storedValue, "appleIntelligence")
    }

    /// An install from before multi-provider support has "claude" persisted for
    /// the engine; it must come back as the Claude cloud engine, not the
    /// on-device default.
    func testLegacyClaudeEngineValueMigrates() {
        let d = makeDefaults()
        d.set("claude", forKey: "cleanupEngine")
        XCTAssertEqual(AppSettings(defaults: d).engine, .cloud(.claude))
    }

    /// An unrecognised stored engine (e.g. a provider removed in a later build)
    /// falls back to on-device rather than crashing.
    func testUnknownStoredEngineFallsBackToAppleIntelligence() {
        let d = makeDefaults()
        d.set("mystery-provider", forKey: "cleanupEngine")
        XCTAssertEqual(AppSettings(defaults: d).engine, .appleIntelligence)
    }

    /// "None" must survive a relaunch. Storing nil would remove the key and be
    /// read back as "never configured", silently restoring the Claude default.
    func testNoFallbackChoicePersists() {
        let d = makeDefaults()
        AppSettings(defaults: d).fallbackProvider = nil
        XCTAssertNil(AppSettings(defaults: d).fallbackProvider)
    }

    func testFallbackProviderPersists() {
        let d = makeDefaults()
        AppSettings(defaults: d).fallbackProvider = .deepseek
        XCTAssertEqual(AppSettings(defaults: d).fallbackProvider, .deepseek)
    }

    func testCleanupStylePersists() {
        let d = makeDefaults()
        AppSettings(defaults: d).cleanupStyle = .concise
        XCTAssertEqual(AppSettings(defaults: d).cleanupStyle, .concise)
    }

    func testModelAndHotkeyPersist() {
        let d = makeDefaults()
        let a = AppSettings(defaults: d)
        a.setModelID("claude-opus-4-8", for: .claude)
        a.hotkey = HotkeyConfig(keyCode: 2, modifiers: UInt32(cmdKey | shiftKey))
        let b = AppSettings(defaults: d)
        XCTAssertEqual(b.modelID(for: .claude), "claude-opus-4-8")
        XCTAssertEqual(b.hotkey, HotkeyConfig(keyCode: 2, modifiers: UInt32(cmdKey | shiftKey)))
    }

    /// Model selection is per provider — picking one must not disturb another.
    func testModelSelectionIsPerProvider() {
        let d = makeDefaults()
        let a = AppSettings(defaults: d)
        a.setModelID("claude-opus-4-8", for: .claude)
        a.setModelID("deepseek-v4-pro", for: .deepseek)
        let b = AppSettings(defaults: d)
        XCTAssertEqual(b.modelID(for: .claude), "claude-opus-4-8")
        XCTAssertEqual(b.modelID(for: .deepseek), "deepseek-v4-pro")
    }

    /// The old single-provider key must land in the Claude slot, so an existing
    /// user's model choice survives the upgrade.
    func testLegacyClaudeModelIDMigrates() {
        let d = makeDefaults()
        d.set("claude-sonnet-5", forKey: "claudeModelID")
        XCTAssertEqual(AppSettings(defaults: d).modelID(for: .claude), "claude-sonnet-5")
    }

    /// Same for a previously fetched live model list.
    func testLegacyClaudeModelListMigrates() {
        let d = makeDefaults()
        let legacy = [CleanupModel(id: "claude-custom", displayName: "Custom")]
        d.set(try! JSONEncoder().encode(legacy), forKey: "claudeModels")
        let s = AppSettings(defaults: d)
        XCTAssertEqual(s.models(for: .claude).map(\.id), ["claude-custom"])
        // DeepSeek is untouched by the Claude migration.
        XCTAssertEqual(s.models(for: .deepseek), CloudProvider.deepseek.builtInModels)
    }

    /// Fetched lists persist per provider, and clearing one reverts only that
    /// provider to its built-in list.
    func testFetchedModelsPersistPerProviderAndResetIndependently() {
        let d = makeDefaults()
        let a = AppSettings(defaults: d)
        a.setModels([CleanupModel(id: "x", displayName: "X")], for: .deepseek)
        a.setModels([CleanupModel(id: "y", displayName: "Y")], for: .claude)
        XCTAssertEqual(AppSettings(defaults: d).models(for: .deepseek).map(\.id), ["x"])

        a.resetModels(for: .deepseek)
        let b = AppSettings(defaults: d)
        XCTAssertEqual(b.models(for: .deepseek), CloudProvider.deepseek.builtInModels)
        XCTAssertEqual(b.models(for: .claude).map(\.id), ["y"])
    }

    func testModelCatalog() {
        XCTAssertEqual(CloudProvider.claude.builtInModels.first?.id, "claude-haiku-4-5")
        XCTAssertEqual(CloudProvider.claude.builtInModels.map(\.id).sorted(),
                       ["claude-fable-5", "claude-haiku-4-5", "claude-opus-4-8", "claude-sonnet-5"])
        XCTAssertEqual(CloudProvider.deepseek.builtInModels.map(\.id).sorted(),
                       ["deepseek-v4-flash", "deepseek-v4-pro"])
    }

    /// Every provider's default must exist in its own built-in list, or the
    /// picker opens on a selection it can't display.
    func testEveryProviderDefaultModelIsInItsBuiltInList() {
        for provider in CloudProvider.allCases {
            XCTAssertTrue(provider.builtInModels.contains { $0.id == provider.defaultModelID },
                          "\(provider.rawValue) default \(provider.defaultModelID) missing from built-ins")
        }
    }

    func testSelectedInputDeviceUIDPersists() {
        let d = makeDefaults()
        let a = AppSettings(defaults: d)
        XCTAssertNil(a.selectedInputDeviceUID)   // default: "System Default (auto)"

        a.selectedInputDeviceUID = "AppleUSBAudioEngine:Some Vendor:Some Mic:12345"
        XCTAssertEqual(AppSettings(defaults: d).selectedInputDeviceUID,
                        "AppleUSBAudioEngine:Some Vendor:Some Mic:12345")

        a.selectedInputDeviceUID = nil
        XCTAssertNil(AppSettings(defaults: d).selectedInputDeviceUID)
    }

    func testAppContextEnabledAndAllowlistPersist() {
        let d = UserDefaults(suiteName: "ac.\(UUID().uuidString)")!
        let s = AppSettings(defaults: d)
        XCTAssertFalse(s.appContextEnabled)                 // default off
        XCTAssertTrue(s.appContextAllowlist.isEmpty)        // default empty
        s.appContextEnabled = true
        s.appContextAllowlist = ["com.tinyspeck.slackmacgap"]
        let reloaded = AppSettings(defaults: d)
        XCTAssertTrue(reloaded.appContextEnabled)
        XCTAssertEqual(reloaded.appContextAllowlist, ["com.tinyspeck.slackmacgap"])
    }

    func testPauseMediaWhileRecordingPersists() {
        let d = makeDefaults()
        XCTAssertTrue(AppSettings(defaults: d).pauseMediaWhileRecording)   // default on
        AppSettings(defaults: d).pauseMediaWhileRecording = false
        XCTAssertFalse(AppSettings(defaults: d).pauseMediaWhileRecording)  // explicit false persists
    }
}
