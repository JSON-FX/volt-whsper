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
        XCTAssertEqual(s.claudeModelID, "claude-haiku-4-5")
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
        AppSettings(defaults: d).engine = .claude
        XCTAssertEqual(AppSettings(defaults: d).engine, .claude)
    }

    func testCleanupStylePersists() {
        let d = makeDefaults()
        AppSettings(defaults: d).cleanupStyle = .concise
        XCTAssertEqual(AppSettings(defaults: d).cleanupStyle, .concise)
    }

    func testModelAndHotkeyPersist() {
        let d = makeDefaults()
        let a = AppSettings(defaults: d)
        a.claudeModelID = "claude-opus-4-8"
        a.hotkey = HotkeyConfig(keyCode: 2, modifiers: UInt32(cmdKey | shiftKey))
        let b = AppSettings(defaults: d)
        XCTAssertEqual(b.claudeModelID, "claude-opus-4-8")
        XCTAssertEqual(b.hotkey, HotkeyConfig(keyCode: 2, modifiers: UInt32(cmdKey | shiftKey)))
    }

    func testModelCatalog() {
        XCTAssertEqual(ClaudeModel.all.first?.id, "claude-haiku-4-5")
        XCTAssertEqual(ClaudeModel.all.map(\.id).sorted(),
                       ["claude-fable-5", "claude-haiku-4-5", "claude-opus-4-8", "claude-sonnet-5"])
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
