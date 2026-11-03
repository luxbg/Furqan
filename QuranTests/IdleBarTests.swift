import AppKit
import Foundation
import SwiftUI
import Testing
@testable import Quran

@MainActor
struct IdleBarTests {
    private func bar(_ l: AppLanguage, preparing: Bool = false) -> some View {
        IdleBar(isPreparing: preparing, onHistory: {}, onStart: {}, onSettings: {})
            .environment(\.locale, l.locale).environment(\.layoutDirection, l.layoutDirection)
            .frame(width: 200, height: 68).background(Color.black)
    }

    private func image(_ l: AppLanguage) throws -> NSBitmapImageRep {
        let host = NSHostingView(rootView: bar(l))
        host.frame = CGRect(x: 0, y: 0, width: 200, height: 68)
        host.layoutSubtreeIfNeeded()
        let img = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: img)
        return img
    }

    /// Light (icon-coloured) pixels in the left and right thirds; the mic, gold and dark-iconed, is the middle third.
    private func ink(_ img: NSBitmapImageRep) -> (left: Int, right: Int) {
        var left = 0, right = 0
        for y in 0..<img.pixelsHigh { for x in 0..<img.pixelsWide {
            guard let c = img.colorAt(x: x, y: y)?.usingColorSpace(.sRGB), c.brightnessComponent > 0.6, c.saturationComponent < 0.25 else { continue }
            if x < img.pixelsWide / 3 { left += 1 } else if x >= img.pixelsWide * 2 / 3 { right += 1 }
        } }
        return (left, right)
    }

    @Test func historyAndSettingsSwapSidesInArabic() throws {
        let en = ink(try image(.english)), ar = ink(try image(.arabic))
        #expect(en.left > 20 && en.right > 20)
        #expect(abs(en.left - en.right) > 10)  // clock and gear differ, so a swap shows
        #expect(abs(en.left - ar.right) <= 12 && abs(en.right - ar.left) <= 12)
    }

    @Test func everyButtonIsAtLeast44pt() {
        for style in [RoundIconButton.Style.secondary, .primary, .plain] { #expect(style.size >= 44) }
        #expect(RoundIconButton.Style.primary.size > RoundIconButton.Style.secondary.size)
    }

    @Test func labelsAndTooltipsExistInBothLanguages() {
        for key in ["History", "Start reciting", "Settings", "Show history (\u{2318}Y)", "Open settings (\u{2318},)"] {
            let en = String(localized: String.LocalizationValue(key), bundle: AppLanguage.english.bundle)
            let ar = String(localized: String.LocalizationValue(key), bundle: AppLanguage.arabic.bundle)
            #expect(en == key)
            #expect(ar != key && !ar.isEmpty)
        }
    }

    @Test func shortcutsStayLatinInArabicTooltips() {
        for key in ["Show history (\u{2318}Y)", "Open settings (\u{2318},)"] {
            let ar = String(localized: String.LocalizationValue(key), bundle: AppLanguage.arabic.bundle)
            #expect(ar.contains("\u{2318}"))
        }
    }
}
