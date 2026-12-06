#if os(macOS)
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

    private static let barSize = CGSize(width: 108, height: 200)

    private func idleBar(_ l: AppLanguage, preparing: Bool = false) throws -> NSBitmapImageRep {
        try image(lang(IdleBar(isPreparing: preparing, onHistory: {}, onStart: {}, onSettings: {}), l), size: Self.barSize)
    }

    /// Light, unsaturated (icon-coloured) pixels in the top and bottom fifths (the History and Settings buttons); the gold mic is between.
    private func ink(_ img: NSBitmapImageRep) -> (top: Int, bottom: Int) {
        var top = 0, bottom = 0
        for y in 0..<img.pixelsHigh { for x in 0..<img.pixelsWide {
            guard let c = img.colorAt(x: x, y: y)?.usingColorSpace(.sRGB), c.brightnessComponent > 0.6, c.saturationComponent < 0.25 else { continue }
            if y < img.pixelsHigh * 2 / 5 { top += 1 } else if y >= img.pixelsHigh * 3 / 5 { bottom += 1 }
        } }
        return (top, bottom)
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

    /// The column does not mirror: History stays on top and Settings at the bottom in Arabic (clock and gear differ in ink, so a swap shows).
    @Test func historyStaysOnTopInArabic() throws {
        let en = ink(try idleBar(.english)), ar = ink(try idleBar(.arabic))
        let step = max(en.top, en.bottom) / 50
        #expect(abs(en.top - en.bottom) > 2 * step, "en \(en): clock and gear must differ for a swap to show")
        #expect(abs(ar.top - en.top) <= step && abs(ar.bottom - en.bottom) <= step, "en \(en) ar \(ar)")
    }

    /// Mic 68 pt, on the bar's centre line (16 pt from the trailing edge plus half the bar), vertically centred in the window.
    @Test func idleColumnSitsOnTheCentreLine() throws {
        let size = CGSize(width: 400, height: 300)
        let state = RecitationBarState()
        let bar = RecitationControlBar(state: state, onStartReciting: {}, onStopReciting: {}, onHistory: {}, onSettings: {})
        let img = try image(lang(bar.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing), .english), size: size)
        let mic = try gold(img, points: size)
        #expect(abs(mic.width - 68) <= 2 && abs(mic.height - 68) <= 2)
        #expect(abs(size.width - mic.midX - (RecitationControlBar.sideMargin + RecordingPill.width / 2)) <= 2)
        #expect(abs(mic.midY - size.height / 2) <= 2)
    }

    /// Preparing: History and Settings dim (the disabled look), the mic stays gold.
    @Test func disabledButtonsLookDisabled() throws {
        let ready = ink(try idleBar(.english)), preparing = ink(try idleBar(.english, preparing: true))
        #expect(preparing.top < ready.top / 4 && preparing.bottom < ready.bottom / 4)
        #expect(try gold(try idleBar(.english, preparing: true), points: Self.barSize).width > 60)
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

    /// An Arabic input source types Arabic characters: the physical key (ANSI Y = 16, comma = 43) still works; Latin characters keep priority.
    @Test func shortcutsFallBackToThePhysicalKeyOnNonLatinLayouts() {
        #expect(BarShortcut(characters: "ظ", keyCode: 16, modifiers: .command) == .history)
        #expect(BarShortcut(characters: "،", keyCode: 43, modifiers: .command) == .settings)
        #expect(BarShortcut(characters: "ظ", keyCode: 6, modifiers: .command) == nil)          // another key
        #expect(BarShortcut(characters: "ظ", keyCode: 16, modifiers: [.command, .shift]) == nil)
        #expect(BarShortcut(characters: "ظ", keyCode: nil, modifiers: .command) == nil)
        #expect(BarShortcut(characters: "z", keyCode: 16, modifiers: .command) == nil)         // QWERTZ: Cmd+Z stays Undo
        for latin in ["ö", "ç", "ğ", "ß", "ı", "ś", "ạ"] {                                   // accented Latin is still Latin: the key position does not decide
            #expect(BarShortcut(characters: latin, keyCode: 43, modifiers: .command) == nil)
            #expect(BarShortcut(characters: latin, keyCode: 16, modifiers: .command) == nil)
        }
        #expect(BarShortcut(characters: "y", keyCode: 6, modifiers: .command) == .history)     // character match kept
    }

    /// What the window's key handler does with a shortcut: the glue lives in `perform`, so it is tested here.
    @Test func performToggleHistoryAndRefusals() {
        var router = OverlayRouter()
        var settingsCalls = 0
        func run(_ s: BarShortcut, recording: Bool = false, preparing: Bool = false, settings: Bool = false) -> Bool {
            s.perform(isRecording: recording, isPreparing: preparing, isRepeat: false, router: &router) { settingsCalls += 1; return settings }
        }
        #expect(run(.history) && router.current == .history)
        #expect(run(.history) && router.current == nil)
        #expect(!run(.history, recording: true) && router.current == nil)  // refused: the key goes on
        #expect(!run(.history, preparing: true) && router.current == nil)
        #expect(!run(.settings) && settingsCalls == 1)  // no Settings window yet: not consumed
        #expect(run(.settings, settings: true) && settingsCalls == 2)
        #expect(!run(.settings, recording: true, settings: true) && settingsCalls == 2)
    }

    @Test(arguments: ["y", "ظ"])
    func repeatedHistoryShortcutIsConsumedWithoutToggling(characters: String) throws {
        let shortcut = try #require(BarShortcut(characters: characters, keyCode: 16, modifiers: .command))
        var router = OverlayRouter()
        func press(isRepeat: Bool, isRecording: Bool = false) -> Bool {
            shortcut.perform(isRecording: isRecording, isPreparing: false, isRepeat: isRepeat, router: &router) { false }
        }
        #expect(press(isRepeat: false) && router.current == .history)
        #expect(press(isRepeat: true) && router.current == .history)
        #expect(press(isRepeat: false) && router.current == nil)
        #expect(press(isRepeat: true) && router.current == nil)
        #expect(!press(isRepeat: true, isRecording: true) && router.current == nil)
    }

    /// The busy mic's spinner is dark on gold, not the near-invisible default grey.
    @Test func busySpinnerIsDarkOnGold() throws {
        let img = try idleBar(.english, preparing: true)
        let scale = Double(img.pixelsWide) / Self.barSize.width
        var dark = 0
        for y in 0..<img.pixelsHigh { for x in 0..<img.pixelsWide {
            // Within 14 pt of the mic's centre only the spinner can be dark: the gold is bright and the mic glyph is replaced.
            guard hypot(Double(x) - Self.barSize.width / 2 * scale, Double(y) - Self.barSize.height / 2 * scale) < 14 * scale,
                  let c = img.colorAt(x: x, y: y)?.usingColorSpace(.sRGB), c.brightnessComponent < 0.3 else { continue }
            dark += 1
        } }
        #expect(dark > 20)
    }

    @Test func spaceShortcutRespectsFocusAndAvailability() {
        func action(_ modifiers: NSEvent.ModifierFlags = [], canToggle: Bool = true, popoverOpen: Bool = false,
                    hasFocus: Bool = false, isRepeat: Bool = false) -> BarShortcut.SpaceAction {
            BarShortcut.space(modifiers: modifiers, canToggle: canToggle, popoverOpen: popoverOpen, hasFocus: hasFocus, isRepeat: isRepeat)
        }
        #expect(action() == .toggle)
        #expect(action(.capsLock) == .toggle)
        #expect(action(isRepeat: true) == .consume)
        #expect(action(canToggle: false) == .passThrough)
        #expect(action(popoverOpen: true) == .passThrough)
        #expect(action(hasFocus: true) == .passThrough)
        #expect(action(hasFocus: true, isRepeat: true) == .passThrough)
        for modifier: NSEvent.ModifierFlags in [.command, .shift, .option, .control, .function] {
            #expect(action(modifier) == .passThrough)
        }
    }

    @Test func onlyNativeControlsKeepSpace() {
        let page = NativePageContainer()
        let key = MistakeKey(id: "word", speech: { nil }, press: { _ in true })
        #expect(page.access.fallbackFocus === page)
        #expect(!BarShortcut.keepsSpace(page.access.fallbackFocus))
        #expect(BarShortcut.keepsSpace(key))
        #expect(BarShortcut.keepsSpace(NSTextView(frame: .zero)))
        #expect(BarShortcut.keepsSpace(NSButton(frame: .zero)))
    }

    @Test func labelsAndTooltipsExistInBothLanguages() {
        for key in ["History", "Start reciting", "Recitation", "Start Reciting", "Done", "Settings", "Loading", "Show history (\u{2318}Y)", "Open settings (\u{2318},)"] {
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
#endif
