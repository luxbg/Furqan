import XCTest
@testable import Quran

/// Bugs real audio found (TrackerE2ETests), pinned without the model.
final class TrackerE2ERegressionTests: TrackerTestCase {
    /// Lowest real word seen live (ep2, 7:43 «لِهَذَا»). A cut above it drops the word and the next one reads as a skip.
    private static let lowestRealConfidence: Float = 0.349

    func testLiveConfidenceCutBounds() {
        let cut = TrackerConfig.live.minWordConfidence
        XCTAssertLessThan(cut, Self.lowestRealConfidence)
        // Noise words scored <= 0.24 on ep2 (old tuning figure, not re-measurable on ep3, which invents none): not asserted.
        XCTAssertGreaterThan(cut, 0)
    }

    /// Live recording (7:43): the model gave «لِهَذَا» confidence 0.349. Under the old 0.35 cut it was dropped before the
    /// tracker, the next word read as a skip, and the cursor stayed red there for the rest of the recitation.
    func testBarelyUnderConfidenceWordIsNotASkip() {
        let start = Q.flat(7, 43)
        let weak = (start..<Q.flat(7, 44)).first { Q.text($0) == "لِهَٰذَا" }!
        let count = weak - start + 4
        var tracker = RecitationTracker(reference: Q.reference, config: .live)
        for i in 0..<count {
            tracker.asr(ASRUpdate(windowID: 0, windowStart: 0, final: [r(start + i, 1 + i, p: start + i == weak ? Self.lowestRealConfidence : 0.9)], tentative: []))
        }
        tracker.end()
        let s = tracker.snapshot
        XCTAssertEqual(s.committed.revealed, Set(start..<(start + count)))
        XCTAssertEqual(s.committed.mistakeWords, [])
    }

    /// Dagger alef: the model leaves it out, and may spell it out.
    func testDaggerAlefIsOptional() {
        let ref = "إِلَٰهَكُمْ"
        XCTAssertEqual(ArabicMatch.compare("إِلَهَكُمْ", ref: ref, mode: .connected), .correct)
        XCTAssertEqual(ArabicMatch.compare("إِلَاهَكُمْ", ref: ref, mode: .connected), .correct)
        XCTAssertEqual(ArabicMatch.compare("إِلَهُكُمْ", ref: ref, mode: .connected), .mistake)
        XCTAssertTrue(ArabicMatch.sameLetters("إِلَهَكُمْ", ref))
        XCTAssertTrue(ArabicMatch.isFragment("إِلَهَ", of: ref))
    }

    /// 6:4 opens with words that also open 36:46. «رَبِّهِ», a word still growing into «رَبِّهِمْ», fits 53:18 with the two
    /// words before it, and that must not beat the longer match.
    func testGrowingTailWordDoesNotPullTheLockAway() {
        let start = Q.flat(6, 4)
        let t = TrackerScript()
        let words = (0..<6).map { r(start + $0, 1 + $0) }
        t.onLocating(.asr(final: words))
        t.onLocating(.asr(tentative: [word("رَبِّهِ", 7)]))
        t.onLocating(.asr(tentative: [r(start + 6, 7)]))
    }

    /// A basmala arriving a word at a time, each final on its own, never commits a mistake.
    func testBasmalaArrivingWordByWordStaysClean() {
        let c = Q.flat(113, 1)
        let t = session(lockAt: Q.flat(112, 1), cursorAt: c)
        let b = t.block
        for i in 0..<4 {
            t.on(.asr(final: [r(Q.flat(1, 1) + i, b + i)]), cursor: c, mistakes: [], attempts: [], status: [c: .hidden])
        }
        t.on(.asr(final: [r(c, b + 4)], tentative: [r(c + 1, b + 5)]), cursor: c + 2, mistakes: [], attempts: [], status: [c: .correct], committedCursor: c + 1)
    }

    /// Reviewer's cases: a preamble that isn't clean or isn't first must not lock on its own tail.
    func testMessyPreambleDoesNotLock() {
        let t = TrackerScript()
        for (i, text) in ["أَعُوزُ", "بِاللَّهِ", "مِنَ", "الشَّيْطَانِ", "الرَّجِيمِ"].enumerated() {
            t.onLocating(.asr(final: [word(text, 1 + i)]))
        }
        let u = TrackerScript()
        let basmala = (0..<4).map { Q.text(Q.flat(1, 1) + $0) }
        for (i, text) in (["بِسْ"] + basmala + [Q.text(Q.flat(1, 2))]).enumerated() {
            u.onLocating(.asr(final: [word(text, 1 + i)]))
        }
    }

    /// Tentative words before the first recited word are re-sent as final after the lock: same ordinals, no judging.
    func testPreambleResentAfterLockOnTentativeWords() {
        let start = Q.flat(32, 2)
        let t = TrackerScript()
        let basmala = (0..<4).map { r(Q.flat(1, 1) + $0, 1 + $0) }
        let words = (0..<3).map { r(start + $0, 5 + $0) }
        t.on(.asr(tentative: basmala + words), cursor: start + 3, mistakes: [], attempts: [], status: [start: .correct, start + 3: .hidden])
        t.on(.asr(final: basmala, tentative: words), cursor: start + 3, mistakes: [], attempts: [], status: [start: .correct, start + 3: .hidden])
        t.on(.asr(final: words, tentative: [r(start + 3, 8)]), cursor: start + 4, mistakes: [], attempts: [], status: [start + 3: .correct], committedCursor: start + 3)
    }

    /// 2:25 «مِنْهَا مِنْ»: within a window a word may start like the one just committed.
    func testWordStartingLikeThePreviousOneIsNotDropped() {
        let c = (Q.flat(2, 25)..<Q.flat(2, 26)).first { Q.text($0) == "مِنْهَا" } ?? 0
        XCTAssertEqual(Q.texts(c..<(c + 2)), ["مِنْهَا", "مِنْ"])
        let t = session(lockAt: Q.flat(2, 25), cursorAt: c)
        let b = t.block
        t.on(.asr(final: [r(c, b)], tentative: [r(c + 1, b)]), cursor: c + 2, mistakes: [], attempts: [], status: [c: .correct, c + 1: .correct], committedCursor: c + 1)
        t.on(.asr(final: [r(c + 1, b)], tentative: [r(c + 2, b + 1)]), cursor: c + 3, mistakes: [], attempts: [], status: [c + 1: .correct, c + 2: .correct], committedCursor: c + 2)
    }

    func testTokenWithNoLettersIsIgnored() {
        let (c, t) = (Q.flat(32, 4, 3), session(lockAt: Q.flat(32, 3), cursorAt: Q.flat(32, 4, 3)))
        t.on(.asr(final: [word(".", t.block)], tentative: [r(c, t.block + 1)]), cursor: c + 1, mistakes: [], attempts: [], status: [c: .correct])
    }

    /// The end of the Quran: nothing past the last word.
    func testLastWordOfTheQuran() {
        let last = Q.lastFlat
        let t = session(lockAt: Q.flat(114, 1), cursorAt: last)
        t.on(.asr(final: [r(last, t.block), word("وَ", t.block + 1)]), cursor: nil, mistakes: [], attempts: [], status: [last: .correct])
        t.on(.end, cursor: nil, mistakes: [], attempts: [], status: [:], phase: .finished)
    }
}
