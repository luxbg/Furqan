#if os(macOS)
import AppKit
#else
import UIKit
#endif
import SwiftUI

/// Appearance > Mode (#50). `system` follows the Mac's own Light or Dark.
enum AppearanceMode: String, CaseIterable {
    case light, dark, system

    /// nil = follow the system.
    var colorScheme: ColorScheme? {
        switch self {
        case .light: .light
        case .dark: .dark
        case .system: nil
        }
    }

    #if os(macOS)
    var appearance: NSAppearance? {
        switch self {
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        case .system: nil
        }
    }

    /// Every window, sheet and popover takes it from the app.
    func apply() { NSApp?.appearance = appearance }
    #else
    /// Every window takes it, so the page's colour scheme (and every sheet) follows the choice, not only the system's.
    @MainActor func apply() {
        let style: UIUserInterfaceStyle = switch self { case .light: .light; case .dark: .dark; case .system: .unspecified }
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes { scene.windows.forEach { $0.overrideUserInterfaceStyle = style } }
    }
    #endif
}

/// Appearance > Page colour: the Quran page's background, ink and word-state colours. Two light pages and two dark ones;
/// each mode remembers its own.
nonisolated enum PageShade: String, CaseIterable {
    case ivory, white, original, black

    var isLight: Bool { self == .ivory || self == .white }

    private var hex: (background: String, ink: String) {
        switch self {
        case .ivory: ("f8f3e6", "26221a")
        case .white: ("ffffff", "1f1d1a")
        case .original: ("242322", "ffffff")  // the page as it was before there was a choice
        case .black: ("000000", "ffffff")
        }
    }

    var background: Color { Color(hex: hex.background) }

    /// Ink as 0...255 components, so the gold-to-ink easing can interpolate towards it.
    var inkRGB: (r: Double, g: Double, b: Double) { Self.rgb(hex.ink) }
    var ink: Color { isLight ? Color(hex: hex.ink) : SVGScene.defaultFill }

    /// The page art's own greys and gold (frame, surah banner, ornaments) are drawn for a dark page; on a light one each
    /// becomes that much ink mixed into the paper.
    func art(_ c: Color) -> Color {
        switch self {
        case .ivory: Self.ivoryArt[c] ?? c
        case .white: Self.whiteArt[c] ?? c
        case .original, .black: c
        }
    }

    private static let ivoryArt = PageShade.ivory.artTable()
    private static let whiteArt = PageShade.white.artTable()

    private func artTable() -> [Color: Color] {
        let paper = Self.rgb(hex.background), ink = inkRGB
        let amounts = ["171615": 0.05, "1f1e1d": 0.025, "2c2b2a": 0.09, "3b3a38": 0.18, "7d786f": 0.52, "9b958a": 0.6]
        var table = [Color(hex: "c9a24a"): Color(hex: "96700f")]
        for (dark, t) in amounts {
            func mix(_ a: Double, _ b: Double) -> Double { (a + (b - a) * t) / 255 }
            table[Color(hex: dark)] = Color(red: mix(paper.r, ink.r), green: mix(paper.g, ink.g), blue: mix(paper.b, ink.b))
        }
        return table
    }

    private static func rgb(_ hex: String) -> (r: Double, g: Double, b: Double) {
        let v = UInt32(hex, radix: 16) ?? 0
        return (Double(v >> 16 & 0xFF), Double(v >> 8 & 0xFF), Double(v & 0xFF))
    }
}
