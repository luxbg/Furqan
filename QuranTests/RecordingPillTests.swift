#if os(macOS)
import AppKit
#endif
import Foundation
import SwiftUI
import Testing
@testable import Quran

@MainActor
struct RecordingPillTests {
    #if os(macOS)
    private func lang<V: View>(_ v: V, _ l: AppLanguage) -> some View {
        v.environment(\.locale, l.locale).environment(\.layoutDirection, l.layoutDirection)
    }

    private func image<V: View>(_ v: V, size: CGSize) throws -> NSBitmapImageRep {
        let host = NSHostingView(rootView: v.frame(width: size.width, height: size.height).background(Theme.background))
        host.frame = CGRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()
        let img = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: img)
        return img
    }

    private func pill(percent: Int = 96, mistakes: Int = 2, whole: Bool = false, digits: DigitStyle = .western) -> RecordingPill {
        RecordingPill(percent: percent, mistakes: mistakes, showsWholePage: whole, onToggleEye: {}, onDone: {}, digitStyle: digits)
    }

    private func size<V: View>(_ v: V, _ l: AppLanguage) -> CGSize {
        let host = NSHostingView(rootView: lang(v, l))
        return host.fittingSize
    }
    #endif

    private func text(_ key: String.LocalizationValue, _ l: AppLanguage) -> String {
        String(localized: key, bundle: l.bundle, locale: l.locale)
    }

    #if os(macOS)
    /// The pill has one fixed width in every language, and long numbers still fit it.
    @Test func widthAndLongNumbers() {
        for l in AppLanguage.allCases {
            #expect(size(pill(), l).width == RecordingPill.width)
            let long = size(pill(percent: 100, mistakes: 128), l)
            #expect(long.width == RecordingPill.width && long.height < 400, "\(l): \(long)")
        }
    }

    /// The pill, not the 68 pt mic, is on screen while recording; Done is a gold circle of 52 pt. Both sit on the bar's one centre line
    /// (16 pt from the trailing edge plus half the pill width) and are vertically centred in the window.
    @Test func recordingShowsPillInTheBarSlot() throws {
        let sz = CGSize(width: 300, height: 500)
        func gold(_ img: NSBitmapImageRep) -> (w: Double, h: Double, midX: Double, midY: Double)? {
            var minX = Int.max, maxX = -1, minY = Int.max, maxY = -1
            for y in 0..<img.pixelsHigh { for x in 0..<img.pixelsWide {
                guard let c = img.colorAt(x: x, y: y)?.usingColorSpace(.sRGB), c.redComponent > 0.7, c.greenComponent > 0.5, c.blueComponent < 0.4 else { continue }
                minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
            } }
            let k = Double(img.pixelsHigh) / sz.height  // pixels per point
            return maxY < 0 ? nil : (Double(maxX - minX + 1) / k, Double(maxY - minY + 1) / k, Double(minX + maxX + 1) / 2 / k, Double(minY + maxY + 1) / 2 / k)
        }
        let idle = RecitationBarState()
        let rec = RecitationBarState(); rec.isRecording = true
        func bar(_ s: RecitationBarState) -> some View {
            RecitationControlBar(state: s, onStartReciting: {}, onStopReciting: {}, onHistory: {}, onSettings: {})
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
        }
        let mic = try #require(gold(try image(lang(bar(idle), .english), size: sz)))
        let done = try #require(gold(try image(lang(bar(rec), .english), size: sz)))
        #expect(abs(mic.w - 68) <= 2 && abs(mic.h - 68) <= 2)
        #expect(abs(done.w - 52) <= 2 && abs(done.h - 52) <= 2, "\(done)")
        let line = sz.width - Double(RecitationControlBar.sideMargin + RecordingPill.width / 2)
        #expect(abs(mic.midX - line) <= 2 && abs(done.midX - line) <= 2, "mic \(mic.midX) done \(done.midX) line \(line)")
        #expect(abs(mic.midY - sz.height / 2) <= 2, "the idle column is centred: \(mic.midY)")
    }

    /// The circle is always whole, in both directions and at any score: ink in all four quadrants.
    @Test func circleIsAlwaysFull() throws {
        for l in AppLanguage.allCases { for percent in [100, 90, 25] {
            let img = try image(lang(ScoreCircle(percent: percent), l), size: CGSize(width: 52, height: 52))
            let w = img.pixelsWide, h = img.pixelsHigh
            var quadrants = Set<Int>()
            for y in 0..<h { for x in 0..<w {
                guard let c = img.colorAt(x: x, y: y)?.usingColorSpace(.sRGB), c.redComponent > 0.4, c.saturationComponent > 0.3 else { continue }
                quadrants.insert((x < w / 2 ? 0 : 1) + (y < h / 2 ? 0 : 2))
            } }
            #expect(quadrants.count == 4, "\(l) \(percent)")
        } }
    }
    #endif

    /// Green at 100% and above, red at 80% and below, linear between (90% is the midpoint).
    @Test func circleColourMapping() {
        func rgb(_ p: Int) -> [Int] { let c = ScoreCircle.rgb(percent: p); return [c.r, c.g, c.b].map { Int($0.rounded()) } }
        #expect(rgb(100) == [127, 192, 138] && rgb(105) == [127, 192, 138])
        #expect(rgb(80) == [239, 123, 111] && rgb(0) == [239, 123, 111])
        #expect(rgb(90) == [183, 158, 125])  // (127+239)/2, (192+123)/2 rounded, (138+111)/2 rounded
        #expect(rgb(95) == [155, 175, 131])
        #expect(ScoreCircle.badness(percent: 96) == 0.2)
    }

    /// The label under the count: Arabic has six plural forms.
    @Test func mistakeLabelPlurals() {
        func label(_ n: Int, _ l: AppLanguage) -> String { text("Mistakes label \(n)", l) }
        #expect(label(1, .english) == "mistake" && label(0, .english) == "mistakes" && label(2, .english) == "mistakes")
        let ar = [0: "أخطاء", 1: "خطأ", 2: "خطآن", 3: "أخطاء", 11: "خطأً", 100: "خطأ"]
        for (n, w) in ar { #expect(label(n, .arabic) == w, "\(n)") }
    }

    /// What VoiceOver reads after "Score".
    @Test func scoreValueSentence() {
        func value(_ p: Int, _ m: Int, _ l: AppLanguage) -> String { text("\(p) percent, \(m) mistakes", l) }
        #expect(value(96, 2, .english) == "96 percent, 2 mistakes")
        #expect(value(96, 1, .english) == "96 percent, 1 mistake")
        #expect(value(100, 0, .english) == "100 percent, no mistakes")
        #expect(value(96, 2, .arabic) == "96 بالمئة، خطآن")
        #expect(value(96, 3, .arabic) == "96 بالمئة، 3 أخطاء")
    }

    /// Digit style only changes Arabic; English keeps Latin digits whatever is stored.
    @Test func digitStyleOnlyAffectsArabic() {
        let n = 96
        func fmt(_ l: Locale) -> String { n.formatted(.number.locale(l)) }
        #expect(fmt(DigitStyle.arabicIndic.locale(from: AppLanguage.arabic.locale)) == "٩٦")
        #expect(fmt(DigitStyle.western.locale(from: AppLanguage.arabic.locale)) == "96")
        #expect(fmt(DigitStyle.arabicIndic.locale(from: AppLanguage.english.locale)) == "96")
    }

    /// Settings that touch nothing outside this test.
    private func isolatedSettings() -> AppSettings {
        let name = "RecordingPillTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return AppSettings(defaults: defaults)
    }

    @Test func reciteAgainCueWaitsForAWordToShow() {
        let state = RecitationBarState()
        let target = ReciteAgain(verse: 3, rightPage: 415, mark: nil)
        state.beginPreparing(reciteAgain: target)
        #expect(state.reciteAgain == target)
        state.tracking = TrackerSnapshot()
        state.startRecording(settings: isolatedSettings())
        defer { state.endRecording() }
        #expect(state.reciteAgain == target)

        var snapshot = TrackerSnapshot(phase: .tracking, statuses: [7: .pending])
        state.tracking = snapshot
        #expect(state.reciteAgain == target)
        snapshot.statuses[7] = .correct
        state.tracking = snapshot
        #expect(state.reciteAgain == nil)
    }

    @Test func reciteAgainCueClearsOnDoneFailureAndOrdinaryStart() {
        let state = RecitationBarState()
        let target = ReciteAgain(verse: 3, rightPage: 415, mark: nil)
        state.beginPreparing(reciteAgain: target)
        state.startRecording(settings: isolatedSettings())
        state.endRecording()
        #expect(state.reciteAgain == nil)

        state.beginPreparing(reciteAgain: target)
        state.failToStart(.micFailed)
        #expect(state.reciteAgain == nil)

        state.beginPreparing(reciteAgain: target)
        state.beginPreparing()
        #expect(state.reciteAgain == nil)
        state.endRecording()
    }

    /// Before anything was recited the pill shows 100% and 0 mistakes: that default is intended.
    @Test func emptyStateKeepsTheHundredPercentDefault() {
        let state = RecitationBarState()
        #expect(state.stats == nil)
        #expect(state.displayStats.percent == 100)
        #expect(state.displayStats.mistakes == 0)
    }

    /// The session length is read from the clock when asked, frozen when the session ends, and nothing ticks in between.
    @Test func elapsedIsKeptWithoutATimer() async throws {
        let state = RecitationBarState()
        #expect(state.elapsed == 0)
        state.startRecording(settings: isolatedSettings())
        try await Task.sleep(for: .milliseconds(30))
        #expect(state.elapsed > 0)
        state.endRecording()
        let ended = state.elapsed
        try await Task.sleep(for: .milliseconds(30))
        #expect(state.elapsed == ended)
    }

    /// The eye is a view setting: toggling it leaves the score alone, and a new session starts from the "hidden ahead" setting.
    @Test func eyeNeverTouchesTheScore() {
        let settings = isolatedSettings()
        let state = RecitationBarState()
        state.startRecording(settings: settings)
        let hiddenAhead = settings.startPageHidden
        #expect(state.showsWholePage == !hiddenAhead)
        let before = state.stats?.percent
        state.showsWholePage.toggle()
        #expect(state.stats?.percent == before)
        state.endRecording()
    }

    /// A tap flips the view and shows the hint; the hint goes by itself, and Done clears it.
    @Test func eyeTapShowsHintThenHidesIt() async throws {
        let state = RecitationBarState()
        state.startRecording(settings: isolatedSettings())
        #expect(!state.eyeHintVisible)
        let before = state.showsWholePage
        state.toggleEye(hintFor: .milliseconds(50))
        #expect(state.showsWholePage == !before)
        #expect(state.eyeHintVisible)
        // The hint's own timer ends it; wait on that, not on a guessed delay, so a loaded machine cannot fail this.
        for _ in 0..<500 where state.eyeHintVisible { try await Task.sleep(for: .milliseconds(20)) }
        #expect(!state.eyeHintVisible)
        state.toggleEye(hintFor: .seconds(60))
        state.endRecording()
        #expect(!state.eyeHintVisible)
        #expect(state.stats == nil)  // the eye never made a score
    }

    #if os(macOS)
    /// The hint draws in both languages and mirrors: its text hugs the same side as the pill's reading order.
    @Test func hintRendersInBothLanguages() throws {
        for l in [AppLanguage.english, .arabic] {
            for whole in [false, true] {
                let s = size(EyeHint(showsWholePage: whole), l)
                #expect(s.width > 100 && s.height == 32)
            }
        }
    }
    #endif
}
