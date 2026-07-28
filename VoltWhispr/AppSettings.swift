import Foundation
import Carbon.HIToolbox

/// Which backend cleans up the transcript: the free on-device model, or one of
/// the metered cloud providers.
enum CleanupEngine: CaseIterable, Codable, Hashable, Identifiable, Sendable {
    case appleIntelligence
    case cloud(CloudProvider)

    static var allCases: [CleanupEngine] {
        [.appleIntelligence] + CloudProvider.allCases.map(CleanupEngine.cloud)
    }

    var id: String { storedValue }

    /// Stable string used for both `UserDefaults` and `Codable`. A cloud engine
    /// encodes as the bare provider rawValue, so `.cloud(.claude)` round-trips
    /// through the literal "claude" the pre-multi-provider build wrote — an
    /// existing install keeps its engine selection with no migration code.
    var storedValue: String {
        switch self {
        case .appleIntelligence: return "appleIntelligence"
        case .cloud(let provider): return provider.rawValue
        }
    }

    init?(storedValue: String) {
        if storedValue == "appleIntelligence" {
            self = .appleIntelligence
        } else if let provider = CloudProvider(rawValue: storedValue) {
            self = .cloud(provider)
        } else {
            return nil
        }
    }

    /// The metered provider backing this engine, or `nil` for on-device.
    var provider: CloudProvider? {
        if case .cloud(let provider) = self { return provider }
        return nil
    }

    var displayName: String {
        switch self {
        case .appleIntelligence: return "On-device"
        case .cloud(let provider): return provider.displayName
        }
    }

    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        guard let engine = CleanupEngine(storedValue: raw) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                                                    debugDescription: "Unknown cleanup engine \"\(raw)\""))
        }
        self = engine
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(storedValue)
    }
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
        static let modelIDs = "modelIDByProvider"
        static let models = "modelsByProvider"
        static let fallbackProvider = "fallbackProvider"
        /// Sentinel stored when the user picks "None" for the fallback.
        static let noFallback = "none"
        static let hotkeyCode = "hotkeyKeyCode"
        static let hotkeyMods = "hotkeyModifiers"
        /// Pre-multi-provider keys, read once at init and folded into the
        /// per-provider dictionaries above. Kept (not deleted) so downgrading
        /// to an older build doesn't lose the user's Claude model choice.
        static let legacyClaudeModelID = "claudeModelID"
        static let legacyClaudeModels = "claudeModels"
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
        didSet { defaults.set(engine.storedValue, forKey: Key.engine) }
    }
    /// Which cloud provider to fall back to when on-device Apple Intelligence
    /// fails or is unavailable. `nil` means "don't fall back — surface the
    /// error". Defaults to `.claude`, which is exactly what the pre-DeepSeek
    /// build did unconditionally.
    @Published var fallbackProvider: CloudProvider? {
        // Persist "none" rather than removing the key: `defaults.set(nil,…)`
        // deletes it, which would make an explicit "no fallback" choice
        // indistinguishable from "never configured" and silently revert to the
        // `.claude` default on the next launch.
        didSet { defaults.set(fallbackProvider?.rawValue ?? Key.noFallback, forKey: Key.fallbackProvider) }
    }
    /// The tone/register cleanup rewrites toward. Applies to both cleanup
    /// engines (Apple Intelligence + Claude). Defaults to `.faithful`, which
    /// preserves today's behavior exactly.
    @Published var cleanupStyle: CleanupStyle {
        didSet { defaults.set(cleanupStyle.rawValue, forKey: Key.cleanupStyle) }
    }
    /// Selected model per provider, keyed by `CloudProvider.rawValue`. A missing
    /// entry falls back to that provider's `defaultModelID` — read through
    /// `modelID(for:)` rather than touching this directly.
    @Published private(set) var modelIDByProvider: [String: String] {
        didSet { defaults.set(modelIDByProvider, forKey: Key.modelIDs) }
    }
    /// Models offered in the picker per provider, keyed by
    /// `CloudProvider.rawValue`. Empty until the user runs "Test & Save", at
    /// which point it holds their live list; `models(for:)` falls back to the
    /// provider's built-in list meanwhile.
    @Published private(set) var modelsByProvider: [String: [CleanupModel]] {
        didSet {
            if let data = try? JSONEncoder().encode(modelsByProvider) {
                defaults.set(data, forKey: Key.models)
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

    // MARK: - Per-provider model selection

    /// The model to use for `provider`, falling back to its built-in default.
    func modelID(for provider: CloudProvider) -> String {
        modelIDByProvider[provider.rawValue] ?? provider.defaultModelID
    }

    func setModelID(_ id: String, for provider: CloudProvider) {
        modelIDByProvider[provider.rawValue] = id
    }

    /// The models offered in `provider`'s picker — the user's live list once
    /// they've run "Test & Save", the built-in list until then.
    func models(for provider: CloudProvider) -> [CleanupModel] {
        let stored = modelsByProvider[provider.rawValue] ?? []
        return stored.isEmpty ? provider.builtInModels : stored
    }

    func setModels(_ models: [CleanupModel], for provider: CloudProvider) {
        modelsByProvider[provider.rawValue] = models
    }

    /// Drops `provider`'s fetched model list, reverting its picker to the
    /// built-in one. Used when the user clears that provider's API key.
    func resetModels(for provider: CloudProvider) {
        modelsByProvider[provider.rawValue] = nil
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.engine = CleanupEngine(storedValue: defaults.string(forKey: Key.engine) ?? "")
            ?? .appleIntelligence
        // Unset (never configured) means `.claude`, matching the unconditional
        // Claude fallback earlier builds hard-coded; the "none" sentinel means
        // the user deliberately turned fallback off.
        switch defaults.string(forKey: Key.fallbackProvider) {
        case .none: self.fallbackProvider = .claude
        case Key.noFallback: self.fallbackProvider = nil
        case .some(let raw): self.fallbackProvider = CloudProvider(rawValue: raw)
        }
        self.cleanupStyle = CleanupStyle(rawValue: defaults.string(forKey: Key.cleanupStyle) ?? "")
            ?? .faithful

        // Per-provider model state, migrating the single-provider keys written
        // by earlier builds into the `.claude` slot on first launch.
        var modelIDs = defaults.dictionary(forKey: Key.modelIDs) as? [String: String] ?? [:]
        if modelIDs.isEmpty, let legacy = defaults.string(forKey: Key.legacyClaudeModelID) {
            modelIDs[CloudProvider.claude.rawValue] = legacy
        }
        self.modelIDByProvider = modelIDs

        var models: [String: [CleanupModel]] = [:]
        if let data = defaults.data(forKey: Key.models),
           let decoded = try? JSONDecoder().decode([String: [CleanupModel]].self, from: data) {
            models = decoded
        } else if let data = defaults.data(forKey: Key.legacyClaudeModels),
                  let legacy = try? JSONDecoder().decode([CleanupModel].self, from: data),
                  !legacy.isEmpty {
            models[CloudProvider.claude.rawValue] = legacy
        }
        self.modelsByProvider = models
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
