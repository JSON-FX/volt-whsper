import SwiftUI
import AppKit

/// The Volt Whispr visual system — one identity color, a native 3-role type
/// scale, and the surface tokens the dashboard + popover share. Kept tiny on
/// purpose: everything reads from system semantic colors so light/dark "just
/// work"; the one custom color is the brand accent.
enum Volt {
    /// The identity color — an electric indigo/violet ("Volt"). Brighter in the
    /// dark appearance so it stays legible on dark surfaces. Used only for
    /// selection, the brand mark, focus, and brand data-viz — never as body text.
    static let accent = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.isDark
            ? NSColor(srgbRed: 0.58, green: 0.54, blue: 1.00, alpha: 1)   // #948AFF
            : NSColor(srgbRed: 0.36, green: 0.30, blue: 0.92, alpha: 1)   // #5C4CEB
    })

    /// A deeper indigo for the brand tile's gradient bottom. The gradient lives
    /// ONLY inside the ~26pt mark, so it never becomes the "AI purple gradient".
    static let accentDeep = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.isDark
            ? NSColor(srgbRed: 0.45, green: 0.38, blue: 0.92, alpha: 1)
            : NSColor(srgbRed: 0.28, green: 0.20, blue: 0.80, alpha: 1)
    })

    /// A very soft accent wash for icon tiles and selected rows.
    static let accentSoft = accent.opacity(0.14)

    /// Live-input level (VU) green — a *functional* signal, not brand: green
    /// means "the mic is hearing you," the audio-world convention. Kept because
    /// it's meaningful and the one the user recognizes.
    static let signal = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.isDark
            ? NSColor(srgbRed: 0.30, green: 0.86, blue: 0.46, alpha: 1)   // #4CDB75
            : NSColor(srgbRed: 0.18, green: 0.72, blue: 0.36, alpha: 1)   // #2EB85C
    })

    // MARK: Surfaces
    /// The card fill that floats above the window background (grouped look).
    static let card = Color(nsColor: .controlBackgroundColor)
    static let hairline = Color(nsColor: .separatorColor)
    static let windowBackground = Color(nsColor: .windowBackgroundColor)
}

extension NSAppearance {
    var isDark: Bool { bestMatch(from: [.aqua, .darkAqua]) == .darkAqua }
}

// MARK: - Type roles

extension Font {
    /// Display/brand — SF Pro Rounded. Wordmark and big stat numbers.
    static func voltDisplay(_ size: CGFloat, weight: Font.Weight = .semibold) -> Font {
        .system(size: size, weight: weight, design: .rounded)
    }
    /// Small all-caps section label.
    static var voltEyebrow: Font { .system(size: 11, weight: .semibold) }
    /// Data/utility — SF Mono. Timestamps, counts, hotkeys, model IDs.
    static func voltMono(_ size: CGFloat = 12, weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: .monospaced)
    }
}

// MARK: - Shared components

/// A small uppercase section label with the house tracking.
struct Eyebrow: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text.uppercased())
            .font(.voltEyebrow)
            .tracking(0.7)
            .foregroundStyle(.secondary)
    }
}

/// A rounded brand-tinted tile holding an SF Symbol — the leading glyph on
/// settings groups and the brand lockup. Monochrome (single accent) rather
/// than the iOS rainbow, so it reads as one considered identity.
struct IconTile: View {
    let systemName: String
    var size: CGFloat = 28
    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.3, style: .continuous)
            .fill(Volt.accentSoft)
            .frame(width: size, height: size)
            .overlay(
                Image(systemName: systemName)
                    .font(.system(size: size * 0.5, weight: .semibold))
                    .foregroundStyle(Volt.accent)
            )
    }
}

/// The floating "card" surface used for every grouped block. A quiet fill with
/// a hairline stroke — the native inset-grouped idiom, adaptive to light/dark.
struct CardSurface: ViewModifier {
    var padding: CGFloat = 16
    func body(content: Content) -> some View {
        content
            .padding(padding)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Volt.card)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Volt.hairline.opacity(0.7), lineWidth: 1)
            )
    }
}

extension View {
    func cardSurface(padding: CGFloat = 16) -> some View {
        modifier(CardSurface(padding: padding))
    }
}
