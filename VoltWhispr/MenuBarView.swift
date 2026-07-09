import SwiftUI
import Carbon.HIToolbox
import ApplicationServices

struct MenuBarView: View {
    @EnvironmentObject var controller: DictationController
    @EnvironmentObject var settings: AppSettings
    let keychain: KeychainHelper
    let hotkeyManager: HotkeyManager
    @ObservedObject var frontmostTracker: FrontmostAppTracker

    @State private var apiKeyField = ""
    @State private var recordingHotkey = false
    @State private var keySaved = false
    @State private var keyStatus: String?
    @State private var testingKey = false
    @State private var inputDevices: [AudioInputDevice] = []
    @StateObject private var micMonitor = MicLevelMonitor()
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            Button {
                openWindow(id: "dashboard")
                NSApp.activate(ignoringOtherApps: true)
            } label: {
                Label("Open Dashboard", systemImage: "clock.arrow.circlepath")
            }
            if !controller.lastResult.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Last dictation").font(.caption2).foregroundStyle(.tertiary)
                    Text(controller.lastResult)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                        .textSelection(.enabled)
                }
            }
            Divider()
            settingsSection
        }
        .padding()
        .frame(width: 340)
        // Existence check only — does NOT read the secret, so it won't trigger
        // the Keychain "confidential information" prompt on every popover open.
        .onAppear {
            keySaved = keychain.hasKey()
            inputDevices = AudioDeviceManager.inputDevices()
            micMonitor.start(deviceUID: settings.selectedInputDeviceUID)
        }
        .onDisappear {
            micMonitor.stop()
        }
        .onChange(of: settings.selectedInputDeviceUID) { _, newUID in
            micMonitor.start(deviceUID: newUID)
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: statusIcon).foregroundStyle(statusColor)
            VStack(alignment: .leading) {
                Text("Volt Whispr").font(.headline)
                Text(statusText).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private var settingsSection: some View {
        HStack {
            Picker("Microphone", selection: $settings.selectedInputDeviceUID) {
                Text("System Default (auto)").tag(String?.none)
                ForEach(inputDevices) { device in
                    Text(device.name).tag(String?.some(device.uid))
                }
            }
            MicLevelView(level: micMonitor.level)
        }

        Picker("Cleanup engine", selection: $settings.engine) {
            Text("Apple Intelligence (on-device)").tag(CleanupEngine.appleIntelligence)
            Text("Claude API").tag(CleanupEngine.claude)
        }

        Picker("Cleanup style", selection: $settings.cleanupStyle) {
            ForEach(CleanupStyle.allCases) { Text($0.displayName).tag($0) }
        }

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

        Picker("Claude model", selection: $settings.claudeModelID) {
            ForEach(settings.claudeModels) { model in Text(model.displayName).tag(model.id) }
        }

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

        VStack(alignment: .leading, spacing: 4) {
            Text("Custom words & phrases").font(.caption).foregroundStyle(.secondary)
            TextEditor(text: $settings.customVocabularyRaw)
                .font(.callout)
                .frame(height: 56)
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(.quaternary))
            Text("One per line — e.g. country codes, product names, jargon. Improves recognition of your terms.")
                .font(.caption2).foregroundStyle(.tertiary)
        }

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

        HStack {
            Text("Hotkey:")
            Text(hotkeyDescription).monospaced()
            Spacer()
            Button(recordingHotkey ? "Press keys…" : "Change") { beginRecordingHotkey() }
        }

        Divider()
        Button("Quit Volt Whispr") { NSApplication.shared.terminate(nil) }
    }

    // MARK: status

    private var statusIcon: String {
        switch controller.state {
        case .idle: return "waveform.circle"
        case .recording: return "waveform.circle.fill"
        case .cleaning: return "sparkles"
        case .done: return "checkmark.circle.fill"
        case .error: return "exclamationmark.triangle.fill"
        }
    }
    private var statusColor: Color {
        switch controller.state {
        case .recording: return .red
        case .error: return .orange
        case .done: return .green
        default: return .primary
        }
    }
    private var statusText: String {
        switch controller.state {
        case .idle: return "Idle — press \(hotkeyDescription) to dictate"
        case .recording: return "Listening…"
        case .cleaning: return "Cleaning up…"
        case .done(let p): return "Copied: \(p.prefix(60))"
        case .error(let m): return m
        }
    }

    private var hotkeyDescription: String {
        var parts = ""
        let m = settings.hotkey.modifiers
        if m & UInt32(controlKey) != 0 { parts += "⌃" }
        if m & UInt32(optionKey) != 0 { parts += "⌥" }
        if m & UInt32(shiftKey) != 0 { parts += "⇧" }
        if m & UInt32(cmdKey) != 0 { parts += "⌘" }
        if settings.hotkey.keyCode == UInt32(kVK_Space) { parts += "Space" } else { parts += "Key\(settings.hotkey.keyCode)" }
        return parts
    }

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

