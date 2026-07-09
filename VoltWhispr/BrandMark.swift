import SwiftUI

/// The Volt Whispr lockup: a rounded app-mark tile (the one place a subtle
/// indigo gradient is allowed) holding a white `waveform` glyph, optionally
/// followed by the wordmark in SF Rounded. Used in the popover header and the
/// dashboard sidebar so the app signs its name the same way everywhere.
struct BrandMark: View {
    var size: CGFloat = 26
    var showsWordmark: Bool = true

    var body: some View {
        HStack(spacing: size * 0.34) {
            RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [Volt.accent, Volt.accentDeep],
                        startPoint: .topLeading, endPoint: .bottomTrailing
                    )
                )
                .frame(width: size, height: size)
                .overlay(
                    Image(systemName: "waveform")
                        .font(.system(size: size * 0.54, weight: .bold))
                        .foregroundStyle(.white)
                )
                .shadow(color: Volt.accent.opacity(0.35), radius: size * 0.18, y: 1)

            if showsWordmark {
                Text("Volt Whispr")
                    .font(.voltDisplay(size * 0.62))
                    .foregroundStyle(.primary)
            }
        }
    }
}
