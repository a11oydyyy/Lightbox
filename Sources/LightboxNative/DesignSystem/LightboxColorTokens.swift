import AppKit
import SwiftUI

/// Neutral image-viewing surfaces; accents and Finder tag colors stay semantic.
/// Dynamic NSColors follow the view appearance, including an app-only theme.
enum LightboxColorTokens {
    /// Graphite: the single interaction color. Neutral, so photographs and
    /// Finder tags carry all of the hue in the window.
    static let accent = adaptive("accent", light: 0x2C2C2E, dark: 0xE8E8EB)
    /// Untagged folder and location symbols in the sidebar and gallery.
    static let glyph = adaptive("glyph", light: 0x86868C, dark: 0x8E8E95)

    static let canvas = adaptive("canvas", light: 0xF7F7F8, dark: 0x1C1C1E)
    static let sidebar = adaptive("sidebar", light: 0xEEEEF0, dark: 0x252527)
    static let navigationSelection = adaptive("navigation-selection", light: 0xDDDDDF, dark: 0x3B3B3E)
    /// Popovers: a step above the canvas, or they vanish into it in dark mode.
    static let popover = adaptive("popover", light: 0xFFFFFF, dark: 0x2A2A2C)
    static let control = adaptive("control", light: 0xFFFFFF, dark: 0x323234)
    static let inspection = adaptive("inspection", light: 0xF2F2F3, dark: 0x18181A)
    static let primaryText = adaptive("primary-text", light: 0x242426, dark: 0xF0F0F2)
    static let secondaryText = adaptive("secondary-text", light: 0x545458, dark: 0xC5C5CA)
    static let mutedText = adaptive("muted-text", light: 0x65656B, dark: 0xA4A4AC)
    static let border = adaptive("border", light: 0xD8D8DD, dark: 0x48484F)

    private static func adaptive(_ name: String, light: UInt32, dark: UInt32) -> Color {
        Color(nsColor: NSColor(name: NSColor.Name("Lightbox.\(name)")) { appearance in
            let hex = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            return NSColor(
                srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
                green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255,
                alpha: 1
            )
        })
    }
}
