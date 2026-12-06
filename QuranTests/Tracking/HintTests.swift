import XCTest
import SwiftUI
@testable import Quran

/// The hint key (#44): the next hidden word, blurred then clear, counted as a mistake and drawn plum.
final class HintTests: XCTestCase {
    private let start = Q.flat(32, 2)

    /// Locked on the first 3 words of 32:2, all committed.
    private func locked() -> RecitationTracker {
        var t = RecitationTracker(reference: Q.reference)
        t.asr(ASRUpdate(windowID: 0, windowStart: 0, final: (0..<3).map { word(Q.text(start + $0), 1 + $0) }, tentative: []))
        t.clock(20 * blockSamples)
        t.asr(ASRUpdate(windowID: 0, windowStart: 0, final: [], tentative: []))
        XCTAssertEqual(t.snapshot.committed.cursor, start + 3)
        return t
    }

    func testIgnoredWhileLocating() {
        var t = RecitationTracker(reference: Q.reference)
        t.hint(start)
        XCTAssertEqual(t.snapshot.committed, CommittedState())
    }

    /// A hint is a mistake whether or not the word is then said; matching goes on as if there were no hint.
    func testHintCountsAsAMistakeAndLeavesMatchingAlone() {
        let c = start + 3
        var plain = locked(), hinted = locked()
        hinted.hint(c)
        var s = hinted.snapshot
        XCTAssertEqual(s.status(of: c), .hinted)
        XCTAssertEqual(s.cursor, c, "the reciter still says the word")
        XCTAssertEqual(s.mistakeCount, 1)
        XCTAssertEqual(s.accuracy, 3.0 / 4.0, accuracy: 1e-9)

        let said = ASRUpdate(windowID: 0, windowStart: 0, final: [word(Q.text(c), 30), word(Q.text(c + 1), 31)], tentative: [])
        plain.asr(said); hinted.asr(said)
        plain.end(); hinted.end()
        s = hinted.snapshot
        XCTAssertEqual(s.committed.revealed, plain.snapshot.committed.revealed, "same words matched")
        XCTAssertEqual(s.committed.mistakeWords, [c])
        XCTAssertEqual(s.status(of: c), .hinted, "still a hint once said and finished")
        XCTAssertEqual(s.accuracy, 4.0 / 5.0, accuracy: 1e-9)
        XCTAssertEqual(plain.snapshot.mistakeCount, 0)
    }

    func testAWordAlreadySaidIsNotHinted() {
        var t = locked()
        t.hint(start + 1)
        XCTAssertEqual(t.snapshot.mistakeCount, 0)
    }

    // MARK: Page

    func testRenderStates() {
        XCTAssertEqual(WordRenderState(.hinted), .hinted)
        XCTAssertEqual(WordRenderState.merged(.hinted, .masked), .hinted, "a hint shows a shared glyph")
        XCTAssertEqual(WordRenderState.merged(.hinted, .red), .hinted)
        XCTAssertEqual(WordRenderState.merged(.hintBlurred, .masked), .hintBlurred)
        XCTAssertEqual(WordRenderState.merged(.underlined, .hinted), .underlined)
        XCTAssertEqual(PageRenderer.stateColor(WordRenderState.hinted.rawValue), Color(hex: "C873D4"))
        XCTAssertEqual(PageRenderer.stateColor(WordRenderState.hintBlurred.rawValue), Color(hex: "C873D4"))
        XCTAssertFalse(MistakeSpot.isMistake(WordRenderState.hinted.rawValue), "no popover: nothing was heard")

        let db = Q.database
        var t = locked()
        t.hint(start + 3)
        let page = db.slot(atFlatIndex: start + 3).page, id = db.slot(atFlatIndex: start + 3).svgElementIds[0]
        XCTAssertEqual(wordRenderStates(page: page, snapshot: t.snapshot, database: db)[id], WordRenderState.hinted.rawValue)
        XCTAssertEqual(wordRenderStates(page: page, snapshot: locked().snapshot, database: db, blurredHint: start + 3)[id],
                       WordRenderState.hintBlurred.rawValue, "blurred before the tracker has the hint")
    }

    /// First press: the next hidden word, blurred. Second: clear. Third: the word after it. Never with the eye on.
    func testPresses() {
        let bar = RecitationBarState()
        bar.isRecording = true
        var t = locked()
        bar.tracking = t.snapshot
        XCTAssertEqual(bar.hintPressed(), start + 3)
        XCTAssertEqual(bar.blurredHint, start + 3)
        t.hint(start + 3)
        bar.tracking = t.snapshot
        XCTAssertNil(bar.hintPressed())
        XCTAssertNil(bar.blurredHint)
        XCTAssertEqual(bar.hintPressed(), start + 4)

        // Said while blurred: it clears by itself.
        t.hint(start + 4)
        t.asr(ASRUpdate(windowID: 0, windowStart: 0, final: [], tentative: [word(Q.text(start + 3), 30), word(Q.text(start + 4), 31)]))
        bar.tracking = t.snapshot
        XCTAssertNil(bar.blurredHint)

        bar.blurredHint = start + 5
        bar.showsWholePage = true
        XCTAssertNil(bar.hintPressed(), "the eye on: a press still clears")
        XCTAssertNil(bar.blurredHint)
        XCTAssertNil(bar.hintPressed())
        XCTAssertNil(bar.blurredHint)
    }

    /// Fades in already blurred, never sharp; the second press sharpens it in place.
    func testRevealNeverFlashesSharp() {
        let blurred = WordReveal.hintBlurredState
        let fade = WordReveal.plan(old: ["w": 1], new: ["w": blurred], now: 0, previous: WordReveal(), reduceMotion: false, has: { _ in true }, order: { _ in (0, 0) })
        for at in stride(from: 0.0, through: RevealTiming.duration, by: 0.02) {
            if let v = fade.visual(of: "w", at: at) { XCTAssertEqual(v.blur, WordReveal.hintBlurStep, "at \(at)") }
        }
        XCTAssertEqual(fade.visual(of: "w", at: 0)?.opacity, 0)
        let sharpen = WordReveal.plan(old: ["w": blurred], new: ["w": 4], now: 0, previous: WordReveal(), reduceMotion: false, has: { _ in true }, order: { _ in (0, 0) })
        XCTAssertEqual(sharpen.visual(of: "w", at: 0), .init(opacity: 1, blur: WordReveal.hintBlurStep, fill: .state(4)))
        XCTAssertNil(sharpen.visual(of: "w", at: RevealTiming.duration))
    }

    // MARK: Key

    #if os(macOS)
    func testKey() {
        XCTAssertTrue(BarShortcut.isHint(characters: "h", keyCode: 4, modifiers: []))
        XCTAssertTrue(BarShortcut.isHint(characters: "ا", keyCode: 4, modifiers: []), "Arabic layout: the key at H")
        XCTAssertFalse(BarShortcut.isHint(characters: "h", keyCode: 4, modifiers: .command), "Cmd+H hides the app")
        XCTAssertFalse(BarShortcut.isHint(characters: "j", keyCode: 38, modifiers: []))
        XCTAssertFalse(BarShortcut.isHint(characters: "ت", keyCode: 17, modifiers: []))
    }
    #endif

    // MARK: History

    func testSavedAsAHintAndReviewedPlum() throws {
        var t = locked()
        t.hint(start + 3)
        t.asr(ASRUpdate(windowID: 0, windowStart: 0, final: [word(Q.text(start + 3), 30)], tentative: []))
        t.end()
        let record = try XCTUnwrap(SessionRecordBuilder.build(snapshot: t.snapshot, database: Q.database, date: Date(), duration: 5, audioPath: nil))
        XCTAssertEqual(record.mistakes.map(\.type), [.revealed])
        XCTAssertEqual(record.words.first { $0.flat == start + 3 }?.outcome, .mistake)
        let detail = SessionDetail(record: record, database: Q.database)
        let m = try XCTUnwrap(detail.groups.first?.mistakes.first)
        XCTAssertEqual(m.reason, .hinted)
        XCTAssertFalse(m.heardSomething)
        XCTAssertEqual(GlyphPicker.tones([m])[start + 3], .hinted)
    }
}
