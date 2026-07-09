import SwiftUI
import AppKit
import Combine

/// A live microphone waveform: one centered vertical bar per recent level
/// sample, heights reflecting loudness. Updates in real time from the audio
/// tap so the user can see their voice is actually being heard.
struct WaveformView: View {
    let levels: [Float]

    var body: some View {
        GeometryReader { geo in
            HStack(alignment: .center, spacing: 2) {
                ForEach(levels.indices, id: \.self) { i in
                    Capsule()
                        .fill(Color.red.opacity(0.55 + 0.45 * Double(min(1, levels[i]))))
                        .frame(width: 3, height: max(3, CGFloat(levels[i]) * geo.size.height))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        }
    }
}

/// The floating pill's content — a fixed-size capsule whose interior reflects
/// the current pipeline state, so the user always knows what's happening:
/// waveform + cancel/confirm while recording, a spinner while cleaning, a
/// "Copied — ready to paste" confirmation on success, or the error message.
struct RecordingPillView: View {
    @EnvironmentObject var controller: DictationController

    var body: some View {
        ZStack {
            Capsule(style: .continuous).fill(Color.black.opacity(0.86))
            content.padding(.horizontal, 16)
        }
        .frame(width: 340, height: 44)
        .foregroundStyle(.white)
    }

    @ViewBuilder private var content: some View {
        switch controller.state {
        case .recording:
            HStack(spacing: 12) {
                circleButton("xmark", opacity: 0.18) { await controller.cancelRecording() }
                WaveformView(levels: controller.audioLevels)
                    .frame(maxWidth: .infinity)
                    .frame(height: 22)
                circleButton("checkmark", opacity: 0.30) { await controller.toggle() }
            }
        case .cleaning:
            HStack(spacing: 10) {
                ProgressView().controlSize(.small).tint(.white)
                Text("Cleaning up…").font(.callout)
                Spacer(minLength: 0)
            }
        case .done:
            HStack(spacing: 8) {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                Text(controller.didAutoPaste ? "Pasted ✓" : "Copied — press ⌘V to paste").font(.callout.weight(.medium))
                Spacer(minLength: 0)
            }
        case .error(let message):
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                Text(message).font(.caption).lineLimit(2).multilineTextAlignment(.leading)
                Spacer(minLength: 0)
            }
        case .idle:
            EmptyView()
        }
    }

    private func circleButton(_ symbol: String, opacity: Double,
                              action: @escaping () async -> Void) -> some View {
        Button {
            Task { await action() }
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .bold))
                .frame(width: 22, height: 22)
                .background(Circle().fill(.white.opacity(opacity)))
        }
        .buttonStyle(.plain)
    }
}

/// Owns a borderless, non-activating floating panel that shows the recording
/// pill through the whole record → clean → done/error flow, then hides on
/// idle. Always-on-top and visible across Spaces (without stealing focus), so
/// the user sees the waveform and the outcome no matter which app they're in.
@MainActor
final class RecordingIndicator {
    private let controller: DictationController
    private var panel: NSPanel?
    private var cancellable: AnyCancellable?
    private var autoHideTask: Task<Void, Never>?

    init(controller: DictationController) {
        self.controller = controller
        cancellable = controller.$state
            .receive(on: RunLoop.main)
            .sink { [weak self] state in
                guard let self else { return }
                switch state {
                case .recording, .cleaning:
                    self.cancelAutoHide()
                    self.show()
                case .done, .error:
                    // Show the outcome, then fade out on its own so the pill
                    // doesn't linger. (`.done` also auto-returns to `.idle`.)
                    self.show()
                    self.scheduleAutoHide(after: 5)
                case .idle:
                    self.cancelAutoHide()
                    self.hide()
                }
            }
    }

    private func show() {
        let panel = panel ?? makePanel()
        self.panel = panel
        position(panel)
        panel.orderFrontRegardless()
    }

    private func hide() {
        panel?.orderOut(nil)
    }

    private func scheduleAutoHide(after seconds: UInt64) {
        cancelAutoHide()
        autoHideTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: seconds * 1_000_000_000)
            guard !Task.isCancelled else { return }
            self.hide()
        }
    }

    private func cancelAutoHide() {
        autoHideTask?.cancel()
        autoHideTask = nil
    }

    private func makePanel() -> NSPanel {
        let hosting = NSHostingView(rootView: RecordingPillView().environmentObject(controller))
        hosting.sizingOptions = [.preferredContentSize]

        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 340, height: 44),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.contentView = hosting
        return panel
    }

    private func position(_ panel: NSPanel) {
        panel.layoutIfNeeded()
        guard let screen = NSScreen.main else { return }
        let visible = screen.visibleFrame
        let size = panel.frame.size
        let x = visible.midX - size.width / 2
        let y = visible.maxY - size.height - 10   // just below the menu bar
        panel.setFrameOrigin(NSPoint(x: x, y: y))
    }
}
