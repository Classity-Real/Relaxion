import SwiftUI

/// Single source of truth for Relaxion's dark, iPhone-only palette.
/// Mirrors the HTML concept in `/design/relaxion-concept.html` (kept for
/// reference) but as native SwiftUI `Color`s. All colors are tuned for the
/// dark palette only — there is no light variant, since the app forces
/// dark mode everywhere (see `RelaxionApp`).
enum Theme {
    /// Window / screen background.
    static let background = Color(red: 0x14 / 255, green: 0x14 / 255, blue: 0x14 / 255)
    /// Raised surfaces: cards, bubbles, panels.
    static let surface = Color(red: 0x1C / 255, green: 0x1C / 255, blue: 0x1C / 255)
    /// A step above `surface`, e.g. the composer field.
    static let surfaceRaised = Color(red: 0x24 / 255, green: 0x24 / 255, blue: 0x24 / 255)
    /// Hairline separators.
    static let separator = Color(red: 0x2A / 255, green: 0x2A / 255, blue: 0x2A / 255)

    static let textPrimary = Color(red: 0xEC / 255, green: 0xEC / 255, blue: 0xEA / 255)
    static let textSecondary = Color(red: 0xA8 / 255, green: 0xA8 / 255, blue: 0xA3 / 255)
    static let textTertiary = Color(red: 0x7A / 255, green: 0x7A / 255, blue: 0x76 / 255)

    /// Brand orange used sparingly — primary actions, the active session,
    /// inline accents. Not a general-purpose UI color.
    static let accent = Color(red: 0xE8 / 255, green: 0x70 / 255, blue: 0x3F / 255)
    /// Darker fill used behind solid buttons so white text stays readable
    /// (checked against WCAG AA for normal-size text).
    static let accentFill = Color(red: 0xC2 / 255, green: 0x54 / 255, blue: 0x1F / 255)
    static let accentTint = Color(red: 0xE8 / 255, green: 0x70 / 255, blue: 0x3F / 255).opacity(0.13)

    static let success = Color(red: 0x5F / 255, green: 0xB8 / 255, blue: 0x8A / 255)
    static let danger = Color(red: 0xE2 / 255, green: 0x68 / 255, blue: 0x5C / 255)

    enum Font {
        static let largeTitle = SwiftUI.Font.system(size: 30, weight: .heavy)
        static let title = SwiftUI.Font.system(size: 16, weight: .bold)
        static let body = SwiftUI.Font.system(size: 14.5, weight: .regular)
        static let subhead = SwiftUI.Font.system(size: 13, weight: .regular)
        static let caption = SwiftUI.Font.system(size: 11.5, weight: .medium)
        static let mono = SwiftUI.Font.system(size: 12.5, weight: .regular, design: .monospaced)
    }
}
