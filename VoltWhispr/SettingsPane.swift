import SwiftUI
import ApplicationServices

/// The Dashboard window's "Settings" section: the configure-once settings
/// that used to clutter the menu-bar popover. `MenuBarView` keeps only the
/// quick per-dictation controls (mic, cleanup engine/style, Claude model);
/// everything here — API key, app-aware context, vocabulary, auto-paste,
/// hotkey — moved out to make room. Pure relocation: every control below is
/// still bound to the same shared `AppSettings` instance the popover uses.
struct SettingsPane: View {
    @EnvironmentObject var settings: AppSettings
    let keychain: KeychainHelper
    let hotkeyManager: HotkeyManager
    @ObservedObject var frontmostTracker: FrontmostAppTracker

    @State private var apiKeyField = ""
    @State private var keySaved = false
    @State private var keyStatus: String?
    @State private var testingKey = false
    @State private var recordingHotkey = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                header
                section("Cleanup") { apiKeyRow }
                section("App-aware context") { appContextBlock }
                section("Vocabulary") { vocabularyBlock }
                section("Auto-paste") { autoPasteBlock }
                section("Hotkey") { hotkeyRow }
            }
            .padding(.horizontal, 32)
            .padding(.top, 22)
            .padding(.bottom, 32)
            .frame(maxWidth: 640, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        // Existence check only — does NOT read the secret, so it won't trigger
        // the Keychain "confidential information" prompt on every window open.
        .onAppear {
            keySaved = keychain.hasKey()
        }
    }

    private var header: some View {
        Text("Settings")
            .font(.system(size: 26, weight: .semibold))
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title.uppercased())
                .font(.caption)
                .fontWeight(.medium)
                .foregroundStyle(.secondary)
            content()
        }
    }

    // MARK: - Moved settings blocks (bindings/actions identical to the former popover)

    @ViewBuilder private var apiKeyRow: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                SecureField(keySaved ? "API key saved — paste to replace" : "Anthropic API key",
                            text: $apiKeyField)
                Button(testingKey ? "Testing…" : "Test & Save") {
                    Task { await testAndSaveKey() }
                }
                .disabled(testingKey || apiKeyField.isEmpty)
                Button("Clear") {
                    keychain.deleteAPIKey()
                    apiKeyField = ""
                    keySaved = false
                    keyStatus = nil
                    settings.claudeModels = ClaudeModel.all
                }
            }
            if let keyStatus {
                Text(keyStatus).font(.caption2).foregroundStyle(.secondary)
            } else if keySaved {
                Text("A key is saved.").font(.caption2).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private var appContextBlock: some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle("App-aware context", isOn: $settings.appContextEnabled)
            if settings.appContextEnabled {
                Text("Reads the front app's on-screen text to match names/spellings & tone. On the Claude engine this text is sent to the cloud with your dictation.")
                    .font(.caption2).foregroundStyle(.tertiary)
                if let app = frontmostTracker.lastApp {
                    Button("Allow context from \(app.name)") {
                        settings.appContextAllowlist.insert(app.bundleID)
                    }
                } else {
                    Text("Switch to an app, then reopen this menu to allow it.")
                        .font(.caption2).foregroundStyle(.tertiary)
                }
                ForEach(Array(settings.appContextAllowlist).sorted(), id: \.self) { id in
                    HStack {
                        Text(id).font(.caption).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Button {
                            settings.appContextAllowlist.remove(id)
                        } label: { Image(systemName: "minus.circle") }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    @ViewBuilder private var vocabularyBlock: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Custom words & phrases").font(.caption).foregroundStyle(.secondary)
            TextEditor(text: $settings.customVocabularyRaw)
                .font(.callout)
                .frame(height: 56)
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(.quaternary))
            Text("One per line — e.g. country codes, product names, jargon. Improves recognition of your terms.")
                .font(.caption2).foregroundStyle(.tertiary)
        }
    }

    @ViewBuilder private var autoPasteBlock: some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle("Auto-paste to the active app", isOn: $settings.autoPaste)
            if settings.autoPaste && !AXIsProcessTrusted() {
                Text("Needs Accessibility permission to paste")
                    .font(.caption2).foregroundStyle(.secondary)
                Button("Grant Accessibility…") {
                    requestAccessibilityPrompt()
                    openAccessibilitySettings()
                }
            }
        }
    }

    @ViewBuilder private var hotkeyRow: some View {
        HStack {
            Text("Hotkey:")
            Text(settings.hotkey.description).monospaced()
            Spacer()
            Button(recordingHotkey ? "Press keys…" : "Change") { beginRecordingHotkey() }
        }
    }

    // MARK: - Moved methods (verbatim from MenuBarView)

    private func beginRecordingHotkey() {
        guard !recordingHotkey else { return }
        recordingHotkey = true
        var monitor: Any?
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let mods = CarbonModifierTranslator.carbonModifiers(from: event.modifierFlags)
            guard mods != 0 else { return event } // require at least one modifier
            let config = HotkeyConfig(keyCode: UInt32(event.keyCode), modifiers: mods)
            settings.hotkey = config
            hotkeyManager.register(config)
            recordingHotkey = false
            if let monitor { NSEvent.removeMonitor(monitor) }
            return nil
        }
    }

    /// Validate the entered key against the Anthropic Models API; on success,
    /// save it to the Keychain and populate the model picker with the live list.
    private func testAndSaveKey() async {
        testingKey = true
        keyStatus = "Testing…"
        defer { testingKey = false }
        do {
            let models = try await ClaudeModelsService().listModels(apiKey: apiKeyField)
            keychain.save(apiKeyField)
            keySaved = true
            apiKeyField = ""
            if !models.isEmpty {
                settings.claudeModels = models
                if !models.contains(where: { $0.id == settings.claudeModelID }) {
                    settings.claudeModelID = models.first!.id
                }
            }
            keyStatus = "✓ Key works — \(models.count) models loaded"
        } catch {
            keyStatus = "✗ \(keyErrorMessage(error))"
        }
    }

    private func keyErrorMessage(_ error: Error) -> String {
        switch error {
        case CleanupError.missingAPIKey:
            return "Enter a key first"
        case CleanupError.network(let m):
            return "Network error: \(m)"
        case CleanupError.apiError(let m):
            return (m.contains("authentication_error") || m.contains("invalid x-api-key"))
                ? "Invalid API key" : "API error"
        default:
            return "Couldn't verify key"
        }
    }
}
