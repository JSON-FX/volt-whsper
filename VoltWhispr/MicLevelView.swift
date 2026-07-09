import SwiftUI

/// A compact live level meter: a fixed-width track with a green fill scaled by
/// `level` (0...1). Shown next to the Microphone picker so the user can see
/// whether the selected device is actually picking up sound.
///
/// Deliberately NO `GeometryReader`: inside a self-sizing `MenuBarExtra(.window)`
/// popover a `GeometryReader` creates a layout-sizing ambiguity that throws an
/// exception during AppKit view layout and crashes the popover on open. A fixed
/// track width sidesteps that entirely.
struct MicLevelView: View {
    let level: Float
    private let trackWidth: CGFloat = 46
    private let trackHeight: CGFloat = 8

    /// Clamped to 0...1 and NaN-guarded — a non-finite width would itself throw
    /// during layout.
    private var fill: CGFloat {
        let v = level.isFinite ? level : 0
        return CGFloat(min(1, max(0, v)))
    }

    var body: some View {
        ZStack(alignment: .leading) {
            Capsule().fill(.quaternary)
            Capsule()
                .fill(fill > 0.02 ? Color.green : Color.secondary.opacity(0.4))
                .frame(width: max(2, trackWidth * fill))
        }
        .frame(width: trackWidth, height: trackHeight)
        .animation(.linear(duration: 0.08), value: level)
    }
}
