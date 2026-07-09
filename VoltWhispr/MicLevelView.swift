import SwiftUI

/// A compact live level meter: a track with a fill scaled by `level` (0...1).
/// Shown next to the Microphone picker so the user can see whether the
/// selected device is actually picking up sound.
struct MicLevelView: View {
    let level: Float

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(.quaternary)
                Capsule()
                    .fill(level > 0.02 ? Color.green : Color.secondary.opacity(0.4))
                    .frame(width: max(2, geo.size.width * CGFloat(min(1, level))))
            }
        }
        .frame(width: 46, height: 8)
        .animation(.linear(duration: 0.08), value: level)
    }
}
