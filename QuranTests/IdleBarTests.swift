import AppKit
import Foundation
import SwiftUI
import Testing
@testable import Quran

@MainActor
struct IdleBarTests {
    private func lang<V: View>(_ v: V, _ l: AppLanguage) -> some View {
        v.environment(\.locale, l.locale).environment(\.layoutDirection, l.layoutDirection).background(Color.black)
    }

    private func image<V: View>(_ v: V, size: CGSize) throws -> NSBitmapImageRep {
        let host = NSHostingView(rootView: v.frame(width: size.width, height: size.height))
        host.frame = CGRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()
        let img = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: img)
        return img
    }

    private func idleBar(_ l: AppLanguage, preparing: Bool = false) throws -> NSBitmapImageRep {
        try image(lang(IdleBar(isPreparing: preparing, onHistory: {}, onStart: {}, onSettings: {}), l), size: CGSize(width: 200, height: 68))
    }

    /// Light, unsaturated (icon-coloured) pixels in the left and right thirds; the gold mic is the middle third.
    private func ink(_ img: NSBitmapImageRep) -> (left: Int, right: Int) {
        var left = 0, right = 0
        for y in 0..<img.pixelsHigh { for x in 0..<img.pixelsWide {
            guard let c = img.colorAt(x: x, y: y)?.usingColorSpace(.sRGB), c.brightnessComponent > 0.6, c.saturationComponent < 0.25 else { continue }
            if x < img.pixelsWide / 3 { left += 1 } else if x >= img.pixelsWide * 2 / 3 { right += 1 }
        } }
        return (left, right)
    }

    /// Bounds of the gold (mic) pixels in points, from the top-left.
    private func gold(_ img: NSBitmapImageRep, points: CGSize) throws -> CGRect {
        var minX = Int.max, maxX = -1, minY = Int.max, maxY = -1
        for y in 0..<img.pixelsHigh { for x in 0..<img.pixelsWide {
            guard let c = img.colorAt(x: x, y: y)?.usingColorSpace(.sRGB), c.redComponent > 0.6, c.greenComponent > 0.45, c.blueComponent < 0.4 else { continue }
            minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
        } }
        try #require(maxX >= 0)
        let s = Double(img.pixelsWide) / points.width
        return CGRect(x: Double(minX) / s, y: Double(minY) / s, width: Double(maxX - minX + 1) / s, height: Double(maxY - minY + 1) / s)
    }

    /// Clock and gear have different amounts of ink (about 6% apart), so a swap shows in the counts; mirroring the arrow keeps its count.
    @Test func historyAndSettingsSwapSidesInArabic() throws {
        let en = ink(try idleBar(.english)), ar = ink(try idleBar(.arabic))
        let step = max(en.left, en.right) / 50
        #expect(abs(en.left - en.right) > 2 * step, "en \(en): clock and gear must differ for a swap to show")
        #expect(abs(ar.left - en.right) <= step && abs(ar.right - en.left) <= step, "en \(en) ar \(ar)")
    }

    /// Board A: mic 68 pt, centred in the row, its bottom 28 pt above the window edge: the idle bar is as tall as the idle row.
    @Test func idleRowSitsAtBoardAOffset() throws {
        let size = CGSize(width: 400, height: 300)
        let state = RecitationBarState()
        let bar = RecitationControlBar(state: state, onStartReciting: {}, onStopReciting: {}, onRevealNext: {}, onHistory: {}, onSettings: {})
        let img = try image(lang(bar.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom), .english), size: size)
        let mic = try gold(img, points: size)
        #expect(abs(mic.width - 68) <= 2 && abs(mic.height - 68) <= 2)
        #expect(abs(size.height - mic.maxY - 28) <= 2)
        #expect(abs(mic.midX - size.width / 2) <= 2)
    }

    /// Preparing: History and Settings dim (the disabled look), the mic stays gold.
    @Test func disabledButtonsLookDisabled() throws {
        let ready = ink(try idleBar(.english)), preparing = ink(try idleBar(.english, preparing: true))
        #expect(preparing.left < ready.left / 4 && preparing.right < ready.right / 4)
        #expect(try gold(try idleBar(.english, preparing: true), points: CGSize(width: 200, height: 68)).width > 60)
    }

    @Test func focusRingDrawsInGold() throws {
        let button = RoundIconButton(systemImage: "gearshape", label: "Settings", showsFocusRing: true) {}.padding(8)
        let img = try image(lang(button, .english), size: CGSize(width: 70, height: 70))
        #expect(try gold(img, points: CGSize(width: 70, height: 70)).width > 56)  // ring: 52 + 2 x (4 gap) + stroke
    }

    @Test func shortcutsNeedExactlyCommand() {
        #expect(BarShortcut(characters: "y", modifiers: .command) == .history)
        #expect(BarShortcut(characters: "Y", modifiers: .command) == .history)
        #expect(BarShortcut(characters: ",", modifiers: .command) == .settings)
        #expect(BarShortcut(characters: "y", modifiers: [.command, .capsLock]) == .history)  // Caps Lock is not a chord
        for extra: NSEvent.ModifierFlags in [.shift, .option, .control] {
            #expect(BarShortcut(characters: "y", modifiers: [.command, extra]) == nil)
            #expect(BarShortcut(characters: ",", modifiers: [.command, extra]) == nil)
        }
        #expect(BarShortcut(characters: "y", modifiers: []) == nil)
        #expect(BarShortcut(characters: "z", modifiers: .command) == nil)  // QWERTZ: the key at ANSI Y's position types z
        #expect(BarShortcut(characters: nil, modifiers: .command) == nil)
    }

    /// What the window's key handler does with a shortcut: the glue lives in `perform`, so it is tested here.
    @Test func performToggleHistoryAndRefusals() {
        var router = OverlayRouter()
        var settingsCalls = 0
        func run(_ s: BarShortcut, recording: Bool = false, preparing: Bool = false, settings: Bool = false) -> Bool {
            s.perform(isRecording: recording, isPreparing: preparing, router: &router) { settingsCalls += 1; return settings }
        }
        #expect(run(.history) && router.current == .history)
        #expect(run(.history) && router.current == nil)
        #expect(!run(.history, recording: true) && router.current == nil)  // refused: the key goes on
        #expect(!run(.history, preparing: true) && router.current == nil)
        #expect(!run(.settings) && settingsCalls == 1)  // no Settings window yet: not consumed
        #expect(run(.settings, settings: true) && settingsCalls == 2)
        #expect(!run(.settings, recording: true, settings: true) && settingsCalls == 2)
    }

    /// The busy mic's spinner is dark on gold, not the near-invisible default grey.
    @Test func busySpinnerIsDarkOnGold() throws {
        let img = try idleBar(.english, preparing: true)
        let scale = Double(img.pixelsWide) / 200
        var dark = 0
        for y in 0..<img.pixelsHigh { for x in 0..<img.pixelsWide {
            // Within 14 pt of the mic's centre only the spinner can be dark: the gold is bright and the mic glyph is replaced.
            guard hypot(Double(x) - 100 * scale, Double(y) - 34 * scale) < 14 * scale,
                  let c = img.colorAt(x: x, y: y)?.usingColorSpace(.sRGB), c.brightnessComponent < 0.3 else { continue }
            dark += 1
        } }
        #expect(dark > 20)
    }

    @Test func labelsAndTooltipsExistInBothLanguages() {
        for key in ["History", "Start reciting", "Settings", "Loading", "Show history (\u{2318}Y)", "Open settings (\u{2318},)"] {
            let en = String(localized: String.LocalizationValue(key), bundle: AppLanguage.english.bundle)
            let ar = String(localized: String.LocalizationValue(key), bundle: AppLanguage.arabic.bundle)
            #expect(en == key)
            #expect(ar != key && !ar.isEmpty)
        }
        for key in ["Show history (\u{2318}Y)", "Open settings (\u{2318},)"] {
            #expect(String(localized: String.LocalizationValue(key), bundle: AppLanguage.arabic.bundle).contains("\u{2318}"))
        }
    }
}
