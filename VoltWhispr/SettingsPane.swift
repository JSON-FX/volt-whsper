import SwiftUI
import ApplicationServices

/// The Dashboard's "Settings" page: the configure-once preferences. Grouped
/// into native inset cards (System Settings idiom) — each with a brand-tinted
/// glyph, a title, and a one-line explanation of what it does. Every control is
/// still bound to the same shared `AppSettings` the popover uses; the custom
/// vocabulary moved out to its own Dictionary page.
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
            VStack(alignment: .leading, spacing: 18) {
                masthead
                cleanupCard
                appContextCard
                autoPasteCard
                pauseMediaCard
                recordingIndicatorCard
                shortcutCard
            }
            .padding(.horizontal, 28)
            .padding(.top, 24)
            .padding(.bottom, 28)
            .frame(maxWidth: 680, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        // Existence check only — does NOT read the secret, so it won't trigger
        // the Keychain "confidential information" prompt on every window open.
        .onAppear { keySaved = keychain.hasKey() }
    }

    private var masthead: some View {
        VStack(alignment: .leading, spacing: 6) {
            Eyebrow("Settings")
            Text("Preferences")
                .font(.voltDisplay(28))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Cleanup (API key)

    private var cleanupCard: some View {
        SettingsCard(
            icon: "sparkles",
            title: "Cleanup",
            subtitle: "Claude polishes your dictation in the cloud. On-device Apple Intelligence needs no key."
        ) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    SecureField(keySaved ? "Key saved — paste a new one to replace it" : "Anthropic API key",
                                text: $apiKeyField)
                        .textFieldStyle(.roundedBorder)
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
                    .disabled(!keySaved && apiKeyField.isEmpty)
                }
                if let keyStatus {
                    Text(keyStatus).font(.caption).foregroundStyle(.secondary)
                } else if keySaved {
                    Label("A key is saved to your Keychain.", systemImage: "checkmark.seal.fill")
                        .font(.caption).foregroundStyle(Volt.signal)
                }
            }
        }
    }

    // MARK: - App-aware context

    private var appContextCard: some View {
        SettingsCard(
            icon: "rectangle.on.rectangle.angled",
            title: "App-aware context",
            subtitle: "Match names, spellings, and tone from the app you're dictating into."
        ) {
            VStack(alignment: .leading, spacing: 10) {
                Toggle("Read the front app's on-screen text", isOn: $settings.appContextEnabled)
                    .toggleStyle(.switch)
                if settings.appContextEnabled {
                    Text("With the Claude engine, that on-screen text is sent to the cloud alongside your dictation.")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    Divider().padding(.vertical, 2)
                    Text("Allowed apps").font(.caption).foregroundStyle(.secondary)

                    if let app = frontmostTracker.lastApp {
                        Button {
                            settings.appContextAllowlist.insert(app.bundleID)
                        } label: {
                            Label("Allow context from \(app.name)", systemImage: "plus.circle.fill")
                        }
                        .buttonStyle(.link)
                        .disabled(settings.appContextAllowlist.contains(app.bundleID))
                    } else {
                        Text("Switch to another app, then come back — it'll show up here to allow.")
                            .font(.caption).foregroundStyle(.tertiary)
                    }

                    if settings.appContextAllowlist.isEmpty {
                        Text("None yet — context is only read from apps you allow.")
                            .font(.caption).foregroundStyle(.tertiary)
                    } else {
                        ForEach(Array(settings.appContextAllowlist).sorted(), id: \.self) { id in
                            HStack {
                                Text(id).font(.voltMono(11)).lineLimit(1).truncationMode(.middle)
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Button {
                                    settings.appContextAllowlist.remove(id)
                                } label: { Image(systemName: "minus.circle.fill") }
                                .buttonStyle(.plain)
                                .foregroundStyle(.secondary)
                                .help("Remove")
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: - Auto-paste

    private var autoPasteCard: some View {
        SettingsCard(
            icon: "doc.on.clipboard",
            title: "Auto-paste",
            subtitle: "Drop cleaned text straight into the app you're working in."
        ) {
            VStack(alignment: .leading, spacing: 8) {
                Toggle("Paste into the active app after cleanup", isOn: $settings.autoPaste)
                    .toggleStyle(.switch)
                if settings.autoPaste && !AXIsProcessTrusted() {
                    Label("Needs Accessibility permission to paste for you.", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption).foregroundStyle(.orange)
                    Button("Grant Accessibility…") {
                        requestAccessibilityPrompt()
                        openAccessibilitySettings()
                    }
                    .controlSize(.small)
                }
            }
        }
    }

    // MARK: - Pause media

    private var pauseMediaCard: some View {
        SettingsCard(
            icon: "pause.circle",
            title: "Pause media while recording",
            subtitle: "Silence Spotify, browser audio, and other playback while you dictate, then resume it when you stop."
        ) {
            Toggle("Pause playback during dictation", isOn: $settings.pauseMediaWhileRecording)
                .toggleStyle(.switch)
        }
    }

    // MARK: - Recording indicator

    private var recordingIndicatorCard: some View {
        SettingsCard(
            icon: "waveform",
            title: "Recording indicator",
            subtitle: "Where the live waveform pill floats while you're dictating."
        ) {
            Picker("Position", selection: $settings.recordingPosition) {
                ForEach(RecordingIndicatorPosition.allCases) { Text($0.displayName).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
        }
    }

    // MARK: - Shortcut

    private var shortcutCard: some View {
        SettingsCard(
            icon: "command",
            title: "Shortcut",
            subtitle: "The global key that starts and stops dictation."
        ) {
            HStack(spacing: 12) {
                KeycapChip(text: settings.hotkey.description)
                Spacer()
                Button(recordingHotkey ? "Press keys…" : "Change shortcut") { beginRecordingHotkey() }
                    .controlSize(.small)
            }
        }
    }

    // MARK: - Actions (unchanged behavior)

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

// MARK: - Building blocks

/// A settings group: brand glyph + title + one-line explanation, then content.
private struct SettingsCard<Content: View>: View {
    let icon: String
    let title: String
    let subtitle: String
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                IconTile(systemName: icon)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 15, weight: .semibold))
                    Text(subtitle)
                        .font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardSurface()
    }
}

/// A monospaced "keycap" chip for the current shortcut.
struct KeycapChip: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.voltMono(13, weight: .medium))
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color(nsColor: .textBackgroundColor))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(Volt.hairline, lineWidth: 1)
            )
    }
}
