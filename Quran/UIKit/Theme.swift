#if os(macOS)
import AppKit
#endif
import SwiftUI

/// App palette and sizes from the design canvas ("all boards"). Every screen is built from these.
/// Each colour is a light and a dark one; which shows follows the window's appearance (Settings > Appearance, #50).
nonisolated enum Theme {
    static let background = dynamic("f4f2ec", "242322")
    static let surface = dynamic("ffffff", "2c2b2a")
    static let raised = dynamic("e3dfd5", "3b3a38")
    static let line = dynamic("d6d1c5", "4a4845")
    /// Gold as a fill, the same in both: what is written on it is `onGold`.
    static let gold = Color(hex: "c9a24a")
    static let goldHover = Color(hex: "d6b25c")
    static let goldPressed = Color(hex: "b08a36")
    static let onGold = Color(hex: "242322")
    /// Gold as text, icon, outline or bar on the app's own surfaces: darker in light, where `gold` is only 2.4:1.
    static let goldInk = dynamic("8a6914", "c9a24a")
    static let good = dynamic("1e6b3a", "7fc08a")
    static let bad = dynamic("a51d17", "ef7b6f")
    static let warning = dynamic("8a5a00", "e0b04a")
    static let link = dynamic("1a5fb4", "6ea8ff")
    static let text = dynamic("1f1d1a", "f2efe8")
    static let icon = dynamic("4d4940", "c7c2b8")
    static let textSecondary = dynamic("5f5a52", "a8a399")
    static let textTertiary = dynamic("77726a", "7d786f")
    /// A secondary button's outline: over the 3:1 non-text minimum on the page. `raised` is not.
    static let controlEdge = textTertiary

    static let cardRadius: CGFloat = 14
    static let floatingShadow = dynamic(PlatformColor(white: 0, alpha: 0.18), PlatformColor(white: 0, alpha: 0.45))

    static func dynamic(_ light: String, _ dark: String) -> Color { dynamic(nsColor(light), nsColor(dark)) }

    private static func dynamic(_ light: PlatformColor, _ dark: PlatformColor) -> Color {
        #if os(macOS)
        Color(nsColor: PlatformColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light })
        #else
        Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? dark : light })
        #endif
    }

    private static func nsColor(_ hex: String) -> PlatformColor {
        let v = UInt32(hex, radix: 16) ?? 0
        #if os(macOS)
        return NSColor(srgbRed: CGFloat(v >> 16 & 0xFF) / 255, green: CGFloat(v >> 8 & 0xFF) / 255, blue: CGFloat(v & 0xFF) / 255, alpha: 1)
        #else
        return UIColor(red: CGFloat(v >> 16 & 0xFF) / 255, green: CGFloat(v >> 8 & 0xFF) / 255, blue: CGFloat(v & 0xFF) / 255, alpha: 1)
        #endif
    }
}
