import SwiftUI
import Carbon.HIToolbox

struct MenuBarView: View {
    @EnvironmentObject var controller: DictationController
    @EnvironmentObject var settings: AppSettings
    let keychain: KeychainHelper
    let hotkeyManager: HotkeyManager

    @State private var apiKeyField = ""
    @State private var recordingHotkey = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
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
        .frame(width: 320)
        .onAppear { apiKeyField = keychain.readAPIKey() ?? "" }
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
        Picker("Cleanup engine", selection: $settings.engine) {
            Text("Apple Intelligence (on-device)").tag(CleanupEngine.appleIntelligence)
            Text("Claude API").tag(CleanupEngine.claude)
        }

        Picker("Claude model", selection: $settings.claudeModelID) {
            ForEach(ClaudeModel.all) { model in Text(model.displayName).tag(model.id) }
        }

        HStack {
            SecureField("Anthropic API key", text: $apiKeyField)
            Button("Save") { keychain.save(apiKeyField) }
            Button("Clear") { keychain.deleteAPIKey(); apiKeyField = "" }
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
}
