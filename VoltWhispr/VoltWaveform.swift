import SwiftUI

/// The Volt Whispr signature: a fixed-size row of vertical bars that rise with
/// an input `level` (0...1) in a waveform silhouette (taller in the middle).
/// It's the one motif that ties the app together — the live mic meter, and,
/// in other tints, the brand glyph and the dashboard activity strip.
///
/// Deliberately fixed-size with NO `GeometryReader`: inside the self-sizing
/// `MenuBarExtra(.window)` popover a `GeometryReader` throws during AppKit
/// layout and crashes the popover on open (learned the hard way). Bar widths
/// are computed from the fixed frame, so the whole view sizes statically.
struct VoltBars: View {
    /// Overall drive, 0...1. Every bar scales from this by its envelope weight.
    var level: Float
    /// Bar color when there's signal.
    var color: Color = Volt.signal
    /// Bar color at rest (silence).
    var idleColor: Color = Color.secondary.opacity(0.35)
    var barCount: Int = 5
    var width: CGFloat = 46
    var height: CGFloat = 14
    var spacing: CGFloat = 3
    /// Below this the bars are "at rest" and take the idle color.
    var activeThreshold: Float = 0.04

    private var clamped: CGFloat {
        let v = level.isFinite ? level : 0
        return CGFloat(min(1, max(0, v)))
    }

    /// Center bars weigh ~1.0, edges ~0.45 — a rounded waveform envelope so the
    /// meter reads as a voice, not a flat bar graph.
    private func weight(_ i: Int) -> CGFloat {
        guard barCount > 1 else { return 1 }
        let mid = Double(barCount - 1) / 2
        let d = abs(Double(i) - mid) / mid            // 0 at center → 1 at edge
        return CGFloat(0.45 + 0.55 * cos(d * .pi / 2))
    }

    private var barWidth: CGFloat {
        max(2, (width - spacing * CGFloat(barCount - 1)) / CGFloat(barCount))
    }

    private var active: Bool { level.isFinite && level > activeThreshold }

    var body: some View {
        HStack(alignment: .center, spacing: spacing) {
            ForEach(0..<barCount, id: \.self) { i in
                let h = max(barWidth, height * (0.16 + 0.84 * clamped * weight(i)))
                Capsule()
                    .fill(active ? color : idleColor)
                    .frame(width: barWidth, height: h)
            }
        }
        .frame(width: width, height: height)
        .animation(.linear(duration: 0.08), value: level)
    }
}

/// A compact live level meter shown beside the microphone picker so the user
/// can see the selected mic actually hearing them. Thin wrapper over `VoltBars`
/// with the meter footprint; keeps the `level: Float` API its call sites use.
struct MicLevelView: View {
    let level: Float
    var body: some View {
        VoltBars(level: level, width: 46, height: 14)
    }
}
