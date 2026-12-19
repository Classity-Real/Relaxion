import SwiftUI

/// Single source of truth for Relaxion's palette: strict monochrome.
/// Everything is a shade of gray on near-black — hierarchy comes from
/// luminance (white primary actions, mid-gray secondary text, dim
/// tertiary), never hue. `success`/`danger` differ by luminance and
/// iconography only. Dark-only, iPhone-only (see `project.yml`).
enum Theme {
    /// Window / screen background.
    static let background = Color(white: 0.04)
    /// Raised surfaces: cards, bubbles, panels.
    static let surface = Color(white: 0.09)
    /// A step above `surface`, e.g. the composer field.
    static let surfaceRaised = Color(white: 0.16)
    /// Hairline separators.
    static let separator = Color.white.opacity(0.09)

    static let textPrimary = Color(white: 0.96)
    static let textSecondary = Color(white: 0.66)
    static let textTertiary = Color(white: 0.45)

    /// Brand white — primary actions, active states, inline accents.
    /// Content drawn *on* `accentFill` must be black (see Composer).
    static let accent = Color(white: 0.96)
    /// Fill behind solid primary buttons/avatars.
    static let accentFill = Color(white: 0.96)
    static let accentTint = Color.white.opacity(0.10)
    /// Text/icon color on top of `accentFill`.
    static let onAccent = Color.black

    /// Luminance steps only (monochrome): success reads quiet,
    /// danger reads loudest.
    static let success = Color(white: 0.75)
    static let danger = Color.white

    enum Font {
        static let largeTitle = SwiftUI.Font.system(size: 30, weight: .heavy)
        static let title = SwiftUI.Font.system(size: 16, weight: .bold)
        static let body = SwiftUI.Font.system(size: 14.5, weight: .regular)
        static let subhead = SwiftUI.Font.system(size: 13, weight: .regular)
        static let caption = SwiftUI.Font.system(size: 11.5, weight: .medium)
        static let mono = SwiftUI.Font.system(size: 12.5, weight: .regular, design: .monospaced)
    }
}
