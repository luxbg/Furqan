import XCTest
@testable import Quran

/// The dock's Reveal button: next expected word shown, counted as wrong.
final class RevealNextTests: XCTestCase {
    private let start = Q.flat(32, 2)

    /// Locked on the first 3 words of 32:2, all final, nothing in the tail.
    private func locked() -> RecitationTracker {
        var t = RecitationTracker(reference: Q.reference)
        t.asr(ASRUpdate(windowID: 0, windowStart: 0, final: (0..<3).map { word(Q.text(start + $0), 1 + $0) }, tentative: []))
        t.clock(20 * blockSamples)
        t.asr(ASRUpdate(windowID: 0, windowStart: 0, final: [], tentative: []))
        XCTAssertEqual(t.snapshot.committed.cursor, start + 3)
        return t
    }

    func testDoesNothingWhileLocating() {
        var t = RecitationTracker(reference: Q.reference)
        t.revealNext()
        XCTAssertEqual(t.snapshot.phase, .locating)
        XCTAssertEqual(t.snapshot.committed, CommittedState())
    }

    func testRevealsTheNextWordAndCountsItWrong() {
        var t = locked()
        let c = start + 3
        t.revealNext()
        let s = t.snapshot
        XCTAssertEqual(s.status(of: c), .hinted)
        XCTAssertEqual(s.status(of: c + 1), .hidden, "only one word")
        XCTAssertEqual(s.cursor, c + 1)
        XCTAssertEqual(s.mistakeCount, 1)
        XCTAssertEqual(s.accuracy, 3.0 / 4.0, accuracy: 1e-9)
        XCTAssertEqual(s.committed.attempts, [], "nothing was heard")
    }

    func testEachPressRevealsOneMore() {
        var t = locked()
        t.revealNext()
        t.revealNext()
        XCTAssertEqual(t.snapshot.status(of: start + 3), .hinted)
        XCTAssertEqual(t.snapshot.status(of: start + 4), .hinted)
        XCTAssertEqual(t.snapshot.cursor, start + 5)
        XCTAssertEqual(t.snapshot.mistakeCount, 2)
    }

    /// Reading the revealed word aloud, then carrying on: no red, nothing counted twice.
    func testReadingTheRevealedWordIsHarmless() {
        var t = locked()
        let c = start + 3
        t.revealNext()
        t.asr(ASRUpdate(windowID: 0, windowStart: 0, final: [word(Q.text(c), 30)], tentative: [word(Q.text(c + 1), 31)]))
        var s = t.snapshot
        XCTAssertEqual(s.status(of: c), .hinted)
        XCTAssertEqual(s.status(of: c + 1), .correct)
        XCTAssertEqual(s.cursor, c + 2)
        XCTAssertEqual(s.committed.mistakeWords, [c])
        XCTAssertEqual(s.committed.attempts, [])
        t.asr(ASRUpdate(windowID: 0, windowStart: 0, final: [word(Q.text(c + 1), 31)], tentative: []))
        s = t.snapshot
        XCTAssertEqual(s.committed.mistakeWords, [c])
        XCTAssertEqual(s.status(of: c + 1), .correct)
    }

    func testCarryingOnWithoutReadingItAloud() {
        var t = locked()
        let c = start + 3
        t.revealNext()
        t.asr(ASRUpdate(windowID: 0, windowStart: 0, final: [word(Q.text(c + 1), 30)], tentative: []))
        t.clock(40 * blockSamples)
        t.asr(ASRUpdate(windowID: 0, windowStart: 0, final: [], tentative: []))
        XCTAssertEqual(t.snapshot.committed.cursor, c + 2, "the committed cursor passed the revealed word")
        XCTAssertEqual(t.snapshot.status(of: c + 1), .correct)
        XCTAssertEqual(t.snapshot.committed.mistakeWords, [c])
    }

    /// The word the user sees as next is in the live layer: tail words before it haven't been promoted yet.
    func testWithRevealedWordsStillInTheTail() {
        var t = locked()
        let c = start + 3
        t.asr(ASRUpdate(windowID: 0, windowStart: 0, final: [], tentative: [word(Q.text(c), 30)]))
        XCTAssertEqual(t.snapshot.cursor, c + 1)
        t.revealNext()
        XCTAssertEqual(t.snapshot.status(of: c), .correct)
        XCTAssertEqual(t.snapshot.status(of: c + 1), .hinted)
        XCTAssertEqual(t.snapshot.cursor, c + 2)
        // The tail word goes final; the next one is heard.
        t.asr(ASRUpdate(windowID: 0, windowStart: 0, final: [word(Q.text(c), 30)], tentative: [word(Q.text(c + 2), 31)]))
        let s = t.snapshot
        XCTAssertEqual(s.committed.cursor, c + 2, "past the revealed word")
        XCTAssertEqual(s.status(of: c + 2), .correct)
        XCTAssertEqual(s.committed.mistakeWords, [c + 1])
    }

    /// Stuck on a word after getting it wrong: Reveal gets past it, in its own colour, still one mistake.
    func testAfterAWrongAttempt() {
        var t = locked()
        let c = start + 3
        t.asr(ASRUpdate(windowID: 0, windowStart: 0, final: [word("نَصَرَ", 30), word("نَصَرَ", 31)], tentative: [word(Q.text(c + 1), 32)]))
        XCTAssertEqual(t.snapshot.status(of: c), .mistakeCommitted)
        t.revealNext()
        let s = t.snapshot
        XCTAssertEqual(s.status(of: c), .hinted)
        XCTAssertEqual(s.mistakeCount, 1)
        XCTAssertEqual(s.committed.attempts.count, 2, "both attempts stay logged")
    }

    /// A wrong word still in the tail when the button is pressed was aimed at the revealed word, not the one after.
    func testWrongWordHeardBeforeThePressIsNotCountedAgainstTheNextWord() {
        var t = locked()
        let c = start + 3
        let wrong = word("نَصَرَ", 30)
        t.asr(ASRUpdate(windowID: 0, windowStart: 0, final: [], tentative: [wrong]))
        XCTAssertEqual(t.snapshot.status(of: c), .mistakeLive)
        t.revealNext()
        XCTAssertEqual(t.snapshot.status(of: c), .hinted)
        XCTAssertEqual(t.snapshot.status(of: c + 1), .hidden, "no red on the next word")
        XCTAssertEqual(t.snapshot.cursor, c + 1)

        t.asr(ASRUpdate(windowID: 0, windowStart: 0, final: [wrong], tentative: [word(Q.text(c + 1), 31)]))
        var s = t.snapshot
        XCTAssertEqual(s.committed.mistakeWords, [c], "promoted without a second mistake")
        XCTAssertEqual(s.status(of: c + 1), .correct)

        // A wrong word heard after the press still counts.
        let later = word("نَصَرَ", 40)
        t.asr(ASRUpdate(windowID: 0, windowStart: 0, final: [word(Q.text(c + 1), 31), later], tentative: [word("نَصَرَ", 41)]))
        s = t.snapshot
        XCTAssertEqual(s.committed.mistakeWords, [c, c + 2])
    }

    /// Tail [wrong, c], press on c + 1: the wrong word was aimed at c, which is before the press. It still counts.
    func testWrongWordOnAnEarlierWordStillCounts() {
        var t = locked()
        let c = start + 3
        let wrong = word("نَصَرَ", 30)
        t.asr(ASRUpdate(windowID: 0, windowStart: 0, final: [], tentative: [wrong, word(Q.text(c), 31)]))
        XCTAssertEqual(t.snapshot.cursor, c + 1)
        t.revealNext()
        t.asr(ASRUpdate(windowID: 0, windowStart: 0, final: [wrong, word(Q.text(c), 31)], tentative: [word(Q.text(c + 2), 32)]))
        let s = t.snapshot
        XCTAssertEqual(s.committed.mistakeWords, [c, c + 1])
        XCTAssertEqual(s.committed.attempts.map(\.flat), [c])
        XCTAssertEqual(s.status(of: c), .correctAfterMistake)
        XCTAssertEqual(s.status(of: c + 1), .hinted)
    }

    /// Said before the press but decoded after it: the decoder runs up to about two blocks behind.
    func testWrongWordDecodedJustAfterThePressIsNotCounted() {
        var t = locked()
        let c = start + 3
        t.clock(30 * blockSamples)
        t.revealNext()
        t.asr(ASRUpdate(windowID: 0, windowStart: 0, final: [word("نَصَرَ", 31), word(Q.text(c + 1), 33)], tentative: []))
        XCTAssertEqual(t.snapshot.committed.mistakeWords, [c])
        XCTAssertEqual(t.snapshot.status(of: c + 1), .correct)
    }

    /// The tail shrinks after the press and a wrong word comes later at a reused ordinal: it counts.
    func testLaterWrongWordAfterARollbackCounts() {
        var t = locked()
        let c = start + 3
        t.asr(ASRUpdate(windowID: 0, windowStart: 0, final: [], tentative: [word("نَصَ", 30), word("نَصَ", 31)]))
        t.revealNext()
        t.asr(ASRUpdate(windowID: 0, windowStart: 0, final: [], tentative: []))
        let later = word("نَصَرَ", 40)
        t.asr(ASRUpdate(windowID: 0, windowStart: 0, final: [later], tentative: [word("نَصَرَ", 41)]))
        XCTAssertEqual(t.snapshot.committed.mistakeWords, [c, c + 1])
    }

    /// A revised sticky word landing on a revealed word moves past it, so the revision isn't lost.
    func testStickyRevisionMovesPastARevealedWord() {
        var t = locked()
        let c = start + 3
        t.asr(ASRUpdate(windowID: 0, windowStart: 0, final: [], tentative: [word(Q.text(c), 30)]))
        t.revealNext()
        XCTAssertEqual(t.snapshot.status(of: c + 1), .hinted)
        t.asr(ASRUpdate(windowID: 0, windowStart: 0, final: [], tentative: [word(Q.text(c + 2), 30)]))
        let s = t.snapshot
        XCTAssertEqual(s.status(of: c), .correct)
        XCTAssertEqual(s.status(of: c + 2), .correct)
        XCTAssertEqual(s.cursor, c + 3)
        XCTAssertEqual(s.committed.mistakeWords, [c + 1])
    }

    func testStaysHintedAfterEnd() {
        var t = locked()
        t.revealNext()
        t.end()
        XCTAssertEqual(t.snapshot.phase, .finished)
        XCTAssertEqual(t.snapshot.status(of: start + 3), .hinted)
        XCTAssertEqual(t.snapshot.status(of: start + 4), .shown)
        t.revealNext()
        XCTAssertEqual(t.snapshot.mistakeCount, 1, "nothing to reveal once finished")
    }

    func testStopsAtTheEndOfTheQuran() {
        var t = RecitationTracker(reference: Q.reference)
        let first = Q.flat(114, 1)
        t.asr(ASRUpdate(windowID: 0, windowStart: 0, final: (0..<Q.lockLength(from: first)!).map { word(Q.text(first + $0), 1 + $0) }, tentative: []))
        for _ in 0..<(Q.lastFlat - first + 5) { t.revealNext() }
        XCTAssertEqual(t.snapshot.status(of: Q.lastFlat), .hinted)
        t.asr(ASRUpdate(windowID: 0, windowStart: 0, final: [word(Q.text(Q.lastFlat), 90)], tentative: [word("وَ", 91)]))
        XCTAssertEqual(t.snapshot.cursor, Q.lastFlat + 1)
    }

    /// Gold: the word just recited, moving with the cursor and with a repeat.
    func testCurrentWord() {
        var t = locked()
        let c = start + 3
        XCTAssertEqual(t.snapshot.currentWord, c - 1)
        t.asr(ASRUpdate(windowID: 0, windowStart: 0, final: [], tentative: [word(Q.text(c), 30)]))
        XCTAssertEqual(t.snapshot.currentWord, c)

        // Repeating from the start: gold follows the repeat, and comes back at the end of it.
        t.asr(ASRUpdate(windowID: 0, windowStart: 0, final: [], tentative: [word(Q.text(c), 30), word(Q.text(start), 31), word(Q.text(start + 1), 32)]))
        XCTAssertEqual(t.snapshot.currentWord, start + 1)
        XCTAssertEqual(t.snapshot.cursor, c + 1)
        XCTAssertEqual(t.snapshot.status(of: start + 1), .correct, "the status itself doesn't change")

        t.end()
        XCTAssertNil(t.snapshot.currentWord, "none once finished")
    }

    func testRedAndRevealedWordsKeepTheirColour() {
        var t = locked()
        let c = start + 3
        t.revealNext()
        XCTAssertNil(t.snapshot.currentWord, "the last word was revealed by the button")
        t.asr(ASRUpdate(windowID: 0, windowStart: 0, final: [], tentative: [word(Q.text(c + 1), 30)]))
        XCTAssertEqual(t.snapshot.currentWord, c + 1)

        var u = locked()
        u.asr(ASRUpdate(windowID: 0, windowStart: 0, final: [word("نَصَرَ", 30), word(Q.text(c), 31)], tentative: [word(Q.text(c + 1), 32)]))
        XCTAssertEqual(u.snapshot.currentWord, c + 1)
        u.asr(ASRUpdate(windowID: 0, windowStart: 0, final: [word(Q.text(c + 1), 32)], tentative: []))
        XCTAssertEqual(u.snapshot.status(of: c), .correctAfterMistake)
    }

    func testCurrentWordRendersGold() {
        let db = Q.database
        let flat = start + 2
        var s = TrackerSnapshot()
        s.phase = .tracking
        s.bound = start
        s.statuses = [flat: .correct]
        s.currentWord = flat
        let states = wordRenderStates(page: db.slot(atFlatIndex: flat).page, snapshot: s, database: db)
        XCTAssertEqual(states[db.slot(atFlatIndex: flat).svgElementIds[0]], WordRenderState.current.rawValue)
    }

    func testRenderState() {
        XCTAssertEqual(WordRenderState(.hinted), .hinted)
        XCTAssertEqual(WordRenderState.merged(.hinted, .masked), .hinted, "a press shows a shared glyph at once")
        XCTAssertEqual(WordRenderState.merged(.hinted, .underlined), .underlined)
        XCTAssertEqual(WordRenderState.merged(.hinted, .visible), .hinted)
    }
}
