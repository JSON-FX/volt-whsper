import SwiftUI
import AppKit
import Combine

/// A live microphone waveform: one centered vertical bar per recent level
/// sample, heights reflecting loudness. Bars read white when you're quiet and
/// warm yellow on peaks — loudness shows up as "charge" — over a faint center
/// baseline. Updates in real time from the audio tap so you can see your voice
/// is actually being heard.
struct WaveformView: View {
    let levels: [Float]

    private let barWidth: CGFloat = 3
    private let barSpacing: CGFloat = 2

    var body: some View {
        GeometryReader { geo in
            // Render only as many bars as genuinely fit the width this view
            // was GIVEN, keeping the freshest samples. The naive "one bar per
            // sample" needs 44 × (3+2) ≈ 218pt — more than the slot between
            // the timer and the buttons — and the overflow drew underneath
            // the cancel button.
            let capacity = max(1, Int((geo.size.width + barSpacing) / (barWidth + barSpacing)))
            let visible = Array(levels.suffix(capacity))
            ZStack {
                Rectangle()
                    .fill(Color.white.opacity(0.12))
                    .frame(height: 1)
                HStack(alignment: .center, spacing: barSpacing) {
                    ForEach(visible.indices, id: \.self) { i in
                        Capsule()
                            .fill(barColor(visible[i]))
                            .frame(width: barWidth, height: max(3, CGFloat(min(1, visible[i])) * geo.size.height))
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            }
        }
        .clipped()   // belt-and-suspenders: nothing may paint outside the slot
    }

    /// White (#FFFFFF) when soft → warm yellow (#FFD84D) on peaks; brightness
    /// also ramps with level.
    private func barColor(_ level: Float) -> Color {
        let l = Double(min(1, max(0, level * 1.05)))
        return Color(red: 1.0, green: 1.0 - 0.153 * l, blue: 1.0 - 0.698 * l)
            .opacity(0.5 + 0.5 * l)
    }
}

/// A small pulsing red dot — the universal "recording" signal. Honors Reduce
/// Motion (stays steady rather than pulsing).
private struct LiveDot: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pulsing = false

    var body: some View {
        Circle()
            .fill(Color(red: 1.0, green: 0.30, blue: 0.30))
            .frame(width: 8, height: 8)
            .opacity(pulsing ? 0.4 : 1)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.7).repeatForever(autoreverses: true),
                       value: pulsing)
            .onAppear { if !reduceMotion { pulsing = true } }
    }
}

/// The floating pill's content — a fixed-size capsule whose interior reflects
/// the current pipeline state, so the user always knows what's happening. While
/// recording: a live dot, the elapsed time, the charge waveform, and
/// cancel/confirm. Then a spinner while cleaning, a "Copied" confirmation on
/// success, or the error message.
struct RecordingPillView: View {
    @EnvironmentObject var controller: DictationController

    /// Bright indigo (the app's Volt accent) tuned to read on the dark pill.
    private let accent = Color(red: 0.42, green: 0.36, blue: 0.95)

    var body: some View {
        ZStack {
            Capsule(style: .continuous).fill(Color(red: 0.10, green: 0.096, blue: 0.15).opacity(0.92))
            Capsule(style: .continuous).strokeBorder(Color.white.opacity(0.08), lineWidth: 0.5)
            content.padding(.horizontal, 14)
        }
        .frame(width: 340, height: 44)
        .foregroundStyle(.white)
    }

    @ViewBuilder private var content: some View {
        switch controller.state {
        case .recording:
            HStack(spacing: 10) {
                LiveDot()
                if let start = controller.recordingStartedAt {
                    TimelineView(.periodic(from: start, by: 1)) { context in
                        Text(elapsed(from: start, to: context.date))
                            .font(.system(size: 12, weight: .medium, design: .monospaced))
                            .monospacedDigit()
                            .foregroundStyle(.white.opacity(0.85))
                    }
                    .fixedSize()
                }
                WaveformView(levels: controller.audioLevels)
                    .frame(maxWidth: .infinity)
                    .frame(height: 22)
                circleButton("xmark", fill: .white.opacity(0.14)) { await controller.cancelRecording() }
                circleButton("checkmark", fill: accent) { await controller.toggle() }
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

    /// Elapsed recording time as `m:ss`.
    private func elapsed(from start: Date, to now: Date) -> String {
        let s = max(0, Int(now.timeIntervalSince(start)))
        return "\(s / 60):" + String(format: "%02d", s % 60)
    }

    private func circleButton(_ symbol: String, fill: Color,
                              action: @escaping () async -> Void) -> some View {
        Button {
            Task { await action() }
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 22, height: 22)
                .background(Circle().fill(fill))
        }
        .buttonStyle(.plain)
    }
}

/// Owns a borderless, non-activating floating panel that shows the recording
/// pill through the whole record → clean → done/error flow, then hides on
/// idle. Always-on-top and visible across Spaces (without stealing focus), so
/// the user sees the waveform and the outcome no matter which app they're in.
/// Its screen position follows `AppSettings.recordingPosition`.
@MainActor
final class RecordingIndicator {
    private let controller: DictationController
    private let settings: AppSettings
    private var panel: NSPanel?
    private var stateCancellable: AnyCancellable?
    private var positionCancellable: AnyCancellable?
    private var autoHideTask: Task<Void, Never>?

    init(controller: DictationController, settings: AppSettings) {
        self.controller = controller
        self.settings = settings
        stateCancellable = controller.$state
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
        // Reposition live if the user changes the position while the pill is up.
        positionCancellable = settings.$recordingPosition
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self, let panel = self.panel, panel.isVisible else { return }
                self.position(panel)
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

    /// Place the pill per the user's chosen edge, inset from the screen's
    /// visible frame (which already excludes the menu bar and Dock).
    private func position(_ panel: NSPanel) {
        panel.layoutIfNeeded()
        guard let screen = NSScreen.main else { return }
        let visible = screen.visibleFrame
        let size = panel.frame.size
        let margin: CGFloat = 16
        let x: CGFloat
        let y: CGFloat
        switch settings.recordingPosition {
        case .top:
            x = visible.midX - size.width / 2
            y = visible.maxY - size.height - 10   // just below the menu bar
        case .bottom:
            x = visible.midX - size.width / 2
            y = visible.minY + margin
        case .left:
            x = visible.minX + margin
            y = visible.midY - size.height / 2
        case .right:
            x = visible.maxX - size.width - margin
            y = visible.midY - size.height / 2
        }
        panel.setFrameOrigin(NSPoint(x: x, y: y))
    }
}
