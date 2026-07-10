import Foundation
import Carbon.HIToolbox

enum CleanupEngine: String, CaseIterable, Codable {
    case appleIntelligence
    case claude
}

struct ClaudeModel: Identifiable, Hashable, Codable {
    let id: String
    let displayName: String

    /// Built-in fallback list, used until the user fetches their live models
    /// from the API via "Test & Save".
    static let all: [ClaudeModel] = [
        ClaudeModel(id: "claude-haiku-4-5", displayName: "Haiku 4.5 (fast)"),
        ClaudeModel(id: "claude-sonnet-5", displayName: "Sonnet 5"),
        ClaudeModel(id: "claude-opus-4-8", displayName: "Opus 4.8"),
        ClaudeModel(id: "claude-fable-5", displayName: "Fable 5"),
    ]
    static let defaultID = "claude-haiku-4-5"
}

struct HotkeyConfig: Equatable {
    var keyCode: UInt32
    var modifiers: UInt32   // Carbon modifier mask (controlKey/optionKey/cmdKey/shiftKey)

    static let defaultConfig = HotkeyConfig(
        keyCode: UInt32(kVK_Space),
        modifiers: UInt32(controlKey | optionKey)
    )

    /// Human-readable rendering, e.g. "⌃⌥Space" or "⌘⇧Key12" — shared by the
    /// menu-bar popover's status line and the Dashboard Settings hotkey row.
    var description: String {
        var parts = ""
        if modifiers & UInt32(controlKey) != 0 { parts += "⌃" }
        if modifiers & UInt32(optionKey) != 0 { parts += "⌥" }
        if modifiers & UInt32(shiftKey) != 0 { parts += "⇧" }
        if modifiers & UInt32(cmdKey) != 0 { parts += "⌘" }
        if keyCode == UInt32(kVK_Space) { parts += "Space" } else { parts += "Key\(keyCode)" }
        return parts
    }
}

/// Where the floating recording pill sits on screen while dictating.
enum RecordingIndicatorPosition: String, CaseIterable, Codable, Identifiable {
    case top, bottom, left, right
    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .top: return "Top"
        case .bottom: return "Bottom"
        case .left: return "Left"
        case .right: return "Right"
        }
    }
}

final class AppSettings: ObservableObject {
    private let defaults: UserDefaults

    private enum Key {
        static let engine = "cleanupEngine"
        static let model = "claudeModelID"
        static let hotkeyCode = "hotkeyKeyCode"
        static let hotkeyMods = "hotkeyModifiers"
        static let claudeModels = "claudeModels"
        static let vocabulary = "customVocabulary"
        static let autoPaste = "autoPaste"
        static let cleanupStyle = "cleanupStyle"
        static let appContextEnabled = "appContextEnabled"
        static let appContextAllowlist = "appContextAllowlist"
        static let inputDevice = "selectedInputDeviceUID"
        static let recordingPosition = "recordingPosition"
        static let pauseMedia = "pauseMediaWhileRecording"
    }

    @Published var engine: CleanupEngine {
        didSet { defaults.set(engine.rawValue, forKey: Key.engine) }
    }
    /// The tone/register cleanup rewrites toward. Applies to both cleanup
    /// engines (Apple Intelligence + Claude). Defaults to `.faithful`, which
    /// preserves today's behavior exactly.
    @Published var cleanupStyle: CleanupStyle {
        didSet { defaults.set(cleanupStyle.rawValue, forKey: Key.cleanupStyle) }
    }
    @Published var claudeModelID: String {
        didSet { defaults.set(claudeModelID, forKey: Key.model) }
    }
    /// The Claude models offered in the picker. Defaults to the built-in list;
    /// replaced with the user's live models when they run "Test & Save".
    @Published var claudeModels: [ClaudeModel] {
        didSet {
            if let data = try? JSONEncoder().encode(claudeModels) {
                defaults.set(data, forKey: Key.claudeModels)
            }
        }
    }
    @Published var hotkey: HotkeyConfig {
        didSet {
            defaults.set(Int(hotkey.keyCode), forKey: Key.hotkeyCode)
            defaults.set(Int(hotkey.modifiers), forKey: Key.hotkeyMods)
        }
    }
    @Published var customVocabularyRaw: String {
        didSet { defaults.set(customVocabularyRaw, forKey: Key.vocabulary) }
    }
    /// Whether cleaned text is auto-pasted (⌘V) into the frontmost app after
    /// cleanup, in addition to being copied to the clipboard. Defaults to on;
    /// requires Accessibility permission to actually paste (see `AutoPaster`).
    @Published var autoPaste: Bool {
        didSet { defaults.set(autoPaste, forKey: Key.autoPaste) }
    }
    /// Whether starting a dictation pauses the system Now Playing session
    /// (Spotify, browser audio, Apple Music, …) and stopping resumes it.
    /// Defaults to on. See `MediaPausing` / `NowPlayingMediaController`.
    @Published var pauseMediaWhileRecording: Bool {
        didSet { defaults.set(pauseMediaWhileRecording, forKey: Key.pauseMedia) }
    }
    @Published var appContextEnabled: Bool {
        didSet { defaults.set(appContextEnabled, forKey: Key.appContextEnabled) }
    }
    @Published var appContextAllowlist: Set<String> {
        didSet { defaults.set(Array(appContextAllowlist), forKey: Key.appContextAllowlist) }
    }
    /// Core Audio input device UID to capture from; nil means "System Default
    /// (auto)". Stores the device's stable UID rather than its AudioDeviceID,
    /// since AudioDeviceIDs are reassigned on reconnect/reboot (see
    /// `AudioDeviceManager`). `defaults.set(_:forKey:)` with a nil `String?`
    /// removes the key, so this round-trips cleanly back to "system default".
    @Published var selectedInputDeviceUID: String? {
        didSet { defaults.set(selectedInputDeviceUID, forKey: Key.inputDevice) }
    }
    /// Where the floating recording pill appears while dictating. Defaults to
    /// the top (just below the menu bar), which is the historical behavior.
    @Published var recordingPosition: RecordingIndicatorPosition {
        didSet { defaults.set(recordingPosition.rawValue, forKey: Key.recordingPosition) }
    }

    /// Cleaned custom-vocabulary terms derived from `customVocabularyRaw`.
    var vocabularyTerms: [String] { Vocabulary.terms(from: customVocabularyRaw) }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.engine = CleanupEngine(rawValue: defaults.string(forKey: Key.engine) ?? "")
            ?? .appleIntelligence
        self.cleanupStyle = CleanupStyle(rawValue: defaults.string(forKey: Key.cleanupStyle) ?? "")
            ?? .faithful
        self.claudeModelID = defaults.string(forKey: Key.model) ?? ClaudeModel.defaultID
        if let data = defaults.data(forKey: Key.claudeModels),
           let models = try? JSONDecoder().decode([ClaudeModel].self, from: data),
           !models.isEmpty {
            self.claudeModels = models
        } else {
            self.claudeModels = ClaudeModel.all
        }
        self.customVocabularyRaw = defaults.string(forKey: Key.vocabulary) ?? ""
        self.autoPaste = defaults.object(forKey: Key.autoPaste) != nil
            ? defaults.bool(forKey: Key.autoPaste) : true
        self.pauseMediaWhileRecording = defaults.object(forKey: Key.pauseMedia) != nil
            ? defaults.bool(forKey: Key.pauseMedia) : true
        self.appContextEnabled = defaults.bool(forKey: Key.appContextEnabled)   // default false
        self.appContextAllowlist = Set(defaults.stringArray(forKey: Key.appContextAllowlist) ?? [])
        self.selectedInputDeviceUID = defaults.string(forKey: Key.inputDevice)  // default nil
        self.recordingPosition = RecordingIndicatorPosition(rawValue: defaults.string(forKey: Key.recordingPosition) ?? "")
            ?? .top
        if defaults.object(forKey: Key.hotkeyCode) != nil {
            self.hotkey = HotkeyConfig(
                keyCode: UInt32(defaults.integer(forKey: Key.hotkeyCode)),
                modifiers: UInt32(defaults.integer(forKey: Key.hotkeyMods))
            )
        } else {
            self.hotkey = .defaultConfig
        }
    }
}
