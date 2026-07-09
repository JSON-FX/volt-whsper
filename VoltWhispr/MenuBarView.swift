import SwiftUI

struct MenuBarView: View {
    @EnvironmentObject var controller: DictationController
    @EnvironmentObject var settings: AppSettings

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
        .onAppear {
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

        Picker("Claude model", selection: $settings.claudeModelID) {
            ForEach(settings.claudeModels) { model in Text(model.displayName).tag(model.id) }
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
        case .idle: return "Idle — press \(settings.hotkey.description) to dictate"
        case .recording: return "Listening…"
        case .cleaning: return "Cleaning up…"
        case .done(let p): return "Copied: \(p.prefix(60))"
        case .error(let m): return m
        }
    }
}
