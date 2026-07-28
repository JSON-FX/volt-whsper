import SwiftUI

/// The menu-bar popover — the per-dictation cockpit. Brand + live status up
/// top, a grouped card of quick controls (which mic, which engine/style/model),
/// the last result, and a footer. Configure-once preferences live on the
/// Dashboard; this stays glanceable.
struct MenuBarView: View {
    @EnvironmentObject var controller: DictationController
    @EnvironmentObject var settings: AppSettings

    @State private var inputDevices: [AudioInputDevice] = []
    @StateObject private var micMonitor = MicLevelMonitor()
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            controls
            if !controller.lastResult.isEmpty { lastDictation }
            footer
        }
        .padding(16)
        .frame(width: 340)
        .onAppear {
            inputDevices = AudioDeviceManager.inputDevices()
            micMonitor.start(deviceUID: settings.selectedInputDeviceUID)
        }
        .onDisappear { micMonitor.stop() }
        .onChange(of: settings.selectedInputDeviceUID) { _, newUID in
            micMonitor.start(deviceUID: newUID)
        }
    }

    // MARK: - Header

    private var header: some View {
        HStack {
            BrandMark(size: 23)
            Spacer()
            statusChip
        }
    }

    private var statusChip: some View {
        HStack(spacing: 5) {
            Circle().fill(statusColor).frame(width: 6, height: 6)
            Text(statusShort)
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(Capsule().fill(Color(nsColor: .controlBackgroundColor)))
        .overlay(Capsule().strokeBorder(Volt.hairline.opacity(0.7), lineWidth: 1))
    }

    // MARK: - Controls

    private var controls: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Microphone + live level
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Microphone").font(.subheadline).foregroundStyle(.secondary)
                    Spacer()
                    MicLevelView(level: micMonitor.level)
                }
                Picker(selection: $settings.selectedInputDeviceUID) {
                    Text("System Default (auto)").tag(String?.none)
                    ForEach(inputDevices) { device in
                        Text(device.name).tag(String?.some(device.uid))
                    }
                } label: { EmptyView() }
                .labelsHidden()
            }

            Divider()

            // Cleanup engine (segmented) + a one-line consequence
            VStack(alignment: .leading, spacing: 6) {
                Text("Cleanup engine").font(.subheadline).foregroundStyle(.secondary)
                Picker(selection: $settings.engine) {
                    ForEach(CleanupEngine.allCases) { engine in
                        Text(engine.displayName).tag(engine)
                    }
                } label: { EmptyView() }
                .labelsHidden()
                .pickerStyle(.segmented)
                Text(engineHelp)
                    .font(.caption).foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Divider()

            // Style, and Claude model (only meaningful on the Claude engine)
            compactPicker("Style", selection: $settings.cleanupStyle) {
                ForEach(CleanupStyle.allCases) { Text($0.displayName).tag($0) }
            }

            if let provider = settings.engine.provider {
                compactPicker("Model", selection: Binding(
                    get: { settings.modelID(for: provider) },
                    set: { settings.setModelID($0, for: provider) }
                )) {
                    ForEach(settings.models(for: provider)) { model in
                        Text(model.displayName).tag(model.id)
                    }
                }
            }
        }
        .cardSurface()
    }

    /// A right-aligned menu picker with a muted leading label — the compact row
    /// shape used for Style and Model.
    @ViewBuilder
    private func compactPicker<T: Hashable, Options: View>(
        _ label: String,
        selection: Binding<T>,
        @ViewBuilder options: () -> Options
    ) -> some View {
        HStack {
            Text(label).font(.subheadline).foregroundStyle(.secondary)
            Spacer()
            Picker(selection: selection, content: options, label: { EmptyView() })
                .labelsHidden()
                .fixedSize()
        }
    }

    private var engineHelp: String {
        guard let provider = settings.engine.provider else {
            return "Runs on your Mac — nothing leaves the device."
        }
        return "Sends your dictation to \(provider.vendorName) to clean up."
    }

    // MARK: - Last dictation

    private var lastDictation: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 5) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.caption2).foregroundStyle(Volt.signal)
                Text("Last dictation — copied")
                    .font(.caption2).foregroundStyle(.secondary)
            }
            Text(controller.lastResult)
                .font(.callout)
                .foregroundStyle(.primary)
                .lineLimit(3)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .cardSurface(padding: 11)
    }

    // MARK: - Footer

    private var footer: some View {
        HStack {
            Button {
                openWindow(id: "dashboard")
                NSApp.activate(ignoringOtherApps: true)
            } label: {
                Label("Open Dashboard", systemImage: "square.grid.2x2")
            }
            .buttonStyle(.bordered)
            Spacer()
            Button("Quit") { NSApplication.shared.terminate(nil) }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Status

    private var statusShort: String {
        switch controller.state {
        case .idle: return "Ready"
        case .recording: return "Listening"
        case .cleaning: return "Cleaning up"
        case .done: return "Copied"
        case .error: return "Error"
        }
    }

    private var statusColor: Color {
        switch controller.state {
        case .idle: return .secondary
        case .recording: return .red
        case .cleaning: return Volt.accent
        case .done: return Volt.signal
        case .error: return .orange
        }
    }
}
