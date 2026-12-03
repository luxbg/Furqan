import SwiftUI

/// Appearance > Page colour (#50): the Quran page's background and ink. The rest of the app stays as it is, and so do the
/// word-state colours: every shade is a night one, so red, plum, gold and green keep their contrast.
enum PageShade: String, CaseIterable {
    case charcoal, warm, black

    var background: Color {
        switch self {
        case .charcoal: Theme.background
        case .warm: Color(hex: "1c1a16")
        case .black: .black
        }
    }

    /// Ink as 0...255 components, so the gold-to-ink easing can interpolate towards it.
    var inkRGB: (r: Double, g: Double, b: Double) { self == .warm ? (233, 220, 191) : (255, 255, 255) }
    var ink: Color { self == .warm ? Color(hex: "e9dcbf") : SVGScene.defaultFill }
}
