import SwiftUI

/// Reading > Brightness (#48): how much the Quran page is dimmed. A page dimmed to nothing is unreadable, so 10% is the floor, and the
/// slider, the percentage shown and the dimming all use the same floored value (a stored 0 reads as 10% and dims as 10%).
enum PageBrightness {
    static let minimum = 0.1
    static func effective(_ stored: Double) -> Double { min(1, max(minimum, stored)) }
    static func dimOpacity(_ stored: Double) -> Double { 1 - effective(stored) }
}

/// Black over the page at `1 - brightness`, click-through. Drawn over the pages (a native Canvas, so no filter reaches it) and under the
/// bar and the History overlay, which are never dimmed.
struct PageDimmer: View {
    let brightness: Double
    var body: some View {
        Color.black.opacity(PageBrightness.dimOpacity(brightness)).allowsHitTesting(false).accessibilityHidden(true)
    }
}
