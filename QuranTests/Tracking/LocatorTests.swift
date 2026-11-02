import XCTest
@testable import Quran

final class LocatorTests: TrackerTestCase {
    /// Feeds each word as its own final update, expects locating through the last one but one.
    private func feedUntilLastWord(_ t: TrackerScript, _ words: [String], from block: Int = 1, hidden: [Int] = [],
                                   file: StaticString = #filePath, line: UInt = #line) {
        for (index, text) in words.enumerated() {
            t.onLocating(.asr(final: [word(text, block + index)]), hidden: hidden, file: file, line: line)
        }
    }

    func testThreeWordLock() {
        let start = Q.flat(32, 2)
        let t = TrackerScript()
        feedUntilLastWord(t, Q.texts(start..<(start + 2)), hidden: [start, start + 1, start + 2, 0, Q.lastFlat])
        t.on(.asr(final: [r(start + 2, 3)]), cursor: start + 3, mistakes: [], attempts: [],
             status: [start: .correct, start + 1: .correct, start + 2: .correct, start + 3: .hidden, start - 1: .shown, 0: .shown])
        XCTAssertEqual(t.snap.bound, start)
        t.assertDeterministic()
    }

    func testLockOnTentativeWordsPromotesNothing() {
        let start = Q.flat(32, 2)
        let t = TrackerScript()
        t.onLocating(.asr(tentative: [r(start, 1)]))
        t.onLocating(.asr(tentative: [r(start, 1), r(start + 1, 2)]))
        t.on(.asr(tentative: [r(start, 1), r(start + 1, 2), r(start + 2, 3)]), cursor: start + 3, mistakes: [], attempts: [],
             status: [start: .correct, start + 2: .correct], committedCursor: start, endSample: 0)
    }

    /// «اللَّهُ الَّذِي خَلَقَ» opens 14:32, 32:4 and 65:12; it takes 6 words to tell 32:4 from 14:32.
    func testAmbiguousOpeningWaits() {
        let start = Q.flat(32, 4)
        XCTAssertGreaterThan(Q.occurrences(from: start, count: 3), 1)
        XCTAssertGreaterThan(Q.occurrences(from: start, count: 5), 1)
        XCTAssertEqual(Q.occurrences(from: start, count: 6), 1)

        let t = TrackerScript()
        feedUntilLastWord(t, Q.texts(start..<(start + 5)), hidden: [start, Q.flat(14, 32), Q.flat(65, 12)])
        t.on(.asr(final: [r(start + 5, 6)]), cursor: start + 6, mistakes: [], attempts: [],
             status: [start: .correct, start + 5: .correct, Q.flat(14, 32): .shown, Q.flat(65, 12): .hidden])
        XCTAssertEqual(t.snap.bound, start)
    }

    /// 39:1 and 45:2 are the same words; a half-heard «إنّ» fits 45:3 but is the start of 39:2's «إنَّا».
    func testUndecidedWordThatStartsTheOtherCandidateWaits() {
        let start = Q.flat(39, 1)
        let t = TrackerScript()
        feedUntilLastWord(t, Q.texts(start..<(start + 6)), hidden: [start, Q.flat(45, 2)])
        t.onLocating(.asr(tentative: [r(Q.flat(45, 3), 7)]), hidden: [start, Q.flat(45, 2), Q.flat(45, 3)])
        t.on(.asr(final: [r(start + 6, 7)]), cursor: start + 7, mistakes: [], attempts: [],
             status: [start: .correct, start + 6: .correct])
        XCTAssertEqual(t.snap.bound, start)
    }

    func testMidAyahStartShowsHeadWords() {
        let bound = Q.flat(32, 3)
        let start = Q.flat(32, 3, 5)
        let t = TrackerScript()
        feedUntilLastWord(t, Q.texts(start..<(start + 3)))
        t.on(.asr(final: [r(start + 3, 4)]), cursor: start + 4, mistakes: [], attempts: [],
             status: [bound: .shown, start - 1: .shown, start: .correct, start + 3: .correct, start + 4: .hidden, bound - 1: .shown])
        XCTAssertEqual(t.snap.bound, bound)

        // Head words are shown, not revealed: they don't count as attempted.
        t.block = 5
        t.settle()
        XCTAssertEqual(t.snap.committed.revealed, Set(start..<(start + 4)))
        XCTAssertEqual(t.snap.accuracy, 1, accuracy: 1e-9)
    }

    /// Head words sit inside [bound, cursor), so backtracking to them is a harmless repeat.
    func testHeadWordsCanBeRepeated() {
        let bound = Q.flat(32, 3)
        let start = Q.flat(32, 3, 5)
        let t = session(lockAt: start)
        let c = start + 4
        let b = t.block
        t.on(.asr(tentative: [r(bound, b)]), cursor: c, mistakes: [], attempts: [], status: [bound: .shown, c: .hidden])
        t.on(.asr(final: [r(bound, b)], tentative: [r(bound + 1, b + 1)]), cursor: c, mistakes: [], attempts: [],
             status: [bound: .shown, bound + 1: .shown, c: .hidden], committedCursor: c)
    }

    func testBufferIsReplayedIntoCommitted() {
        let start = Q.flat(32, 2)
        let t = TrackerScript()
        t.lock(at: start)
        let b = t.block
        t.on(.asr(tentative: [r(start + 3, b)]), cursor: start + 4, mistakes: [], attempts: [],
             status: [start: .correct, start + 3: .correct], committedCursor: start + 3, endSample: 3 * blockSamples)
        XCTAssertTrue(t.snap.committed.revealed.isSuperset(of: start..<(start + 3)))
    }

    /// The locator goes by letters; the replay through `step` still judges marks. The wrong first word is red, and
    /// the two after it are skips because the cursor can't move.
    func testBufferReplayJudgesHarakah() {
        let start = Q.flat(32, 2)
        let wrong = word("تَنْزِيلَ", 1)
        let t = TrackerScript()
        t.onLocating(.asr(final: [wrong]))
        t.onLocating(.asr(final: [r(start + 1, 2)]))
        t.apply(.asr(final: [r(start + 2, 3)]))
        XCTAssertEqual(t.snap.phase, .tracking)
        XCTAssertEqual(t.snap.bound, start)
        XCTAssertEqual(t.snap.cursor, start)
        XCTAssertEqual(t.snap.status(of: start + 1), .hidden, "no reveal past the red word")
        XCTAssertTrue([WordStatus.mistakeCommitted, .mistakeLive].contains(t.snap.status(of: start)), "\(t.snap.status(of: start))")

        t.on(.asr(tentative: [r(start, 4)]), cursor: start + 1, mistakes: [start],
             attempts: [attempt(start, wrong), attempt(start, r(start + 1, 2)), attempt(start, r(start + 2, 3))],
             status: [start: .correctAfterMistake, start + 1: .hidden], committedCursor: start)
    }

    /// A fragment breaks the run but keeps what's before it: the first recited word is still يُدَبِّرُ, not head.
    func testFragmentInBufferKeepsEarlierWords() {
        let start = Q.flat(32, 5)
        let t = TrackerScript()
        t.onLocating(.asr(final: [r(start, 1)]))
        t.onLocating(.asr(final: [word("الْأَ", 2)]))
        t.onLocating(.asr(final: [r(start + 1, 3)]))
        t.onLocating(.asr(final: [r(start + 2, 4)]))
        t.on(.asr(final: [r(start + 3, 5)]), cursor: start + 4, mistakes: [], attempts: [],
             status: [start: .correct, start + 1: .correct, start + 3: .correct, start + 4: .hidden])
        XCTAssertEqual(t.snap.bound, start)
    }

    func testLastTailWordThatIsOnlyAPrefixDoesNotCount() {
        let start = Q.flat(32, 2)
        XCTAssertEqual(Q.text(start + 2), "لَا")
        let t = TrackerScript()
        t.onLocating(.asr(final: [r(start, 1)]))
        t.onLocating(.asr(final: [r(start + 1, 2)], tentative: [word("لَ", 3)]))
        t.on(.asr(tentative: [r(start + 2, 3)]), cursor: start + 3, mistakes: [], attempts: [], status: [start + 2: .correct])
    }

    /// 55:13 occurs 31 times; only the word after it says which.
    func testRepeatedAyah55_13WaitsForTheNextDistinctAyah() {
        let start = Q.flat(55, 13)
        XCTAssertEqual(Q.occurrences(from: start, count: 4), 31)
        let t = TrackerScript()
        feedUntilLastWord(t, Q.texts(start..<(start + 4)), hidden: [start, Q.flat(55, 16)])
        t.on(.asr(final: [r(start + 4, 5)]), cursor: start + 5, mistakes: [], attempts: [],
             status: [start: .correct, start + 3: .correct, start + 4: .correct, start + 5: .hidden, Q.flat(55, 16): .hidden])
        XCTAssertEqual(t.snap.bound, start)
    }

    func test41_45WaitsFor41_46() {
        let start = Q.flat(41, 45)
        let next = Q.flat(41, 46)
        let t = TrackerScript()
        feedUntilLastWord(t, Q.texts(start..<next), hidden: [start, Q.flat(11, 110)])
        t.on(.asr(final: [r(next, 19)]), cursor: next + 1, mistakes: [], attempts: [],
             status: [start: .correct, next - 1: .correct, next: .correct, next + 1: .hidden, Q.flat(11, 110): .shown])
        XCTAssertEqual(t.snap.bound, start)
    }

    func test11_110WaitsFor11_111() {
        let start = Q.flat(11, 110)
        let next = Q.flat(11, 111)
        let t = TrackerScript()
        feedUntilLastWord(t, Q.texts(start..<next), hidden: [start, Q.flat(41, 45)])
        t.on(.asr(final: [r(next, 19)]), cursor: next + 1, mistakes: [], attempts: [],
             status: [start: .correct, next: .correct, Q.flat(41, 45): .hidden])
        XCTAssertEqual(t.snap.bound, start)
    }

    func testNoiseBeforeLockIsNotJudged() {
        let start = Q.flat(32, 2)
        let t = TrackerScript()
        t.onLocating(.asr(final: [word("نَعَمْ", 1)]))
        t.onLocating(.asr(final: [r(start, 2)]))
        t.onLocating(.asr(final: [r(start + 1, 3)]))
        t.on(.asr(final: [r(start + 2, 4)]), cursor: start + 3, mistakes: [], attempts: [], status: [start: .correct, start + 2: .correct])
        XCTAssertEqual(t.snap.bound, start)
    }

    /// Fed word by word, because «بِاللَّهِ مِنَ الشَّيْطَانِ» on its own is a unique run, at 16:98: a locator that
    /// doesn't know the isti'adha while it is still arriving locks there.
    func testLeadingIstiadhaAndBasmalaAreSkipped() {
        let start = Q.flat(32, 2)
        XCTAssertEqual(Q.occurrences(from: Q.flat(16, 98, 5), count: 3), 1)
        let istiadha = ["أَعُوذُ", "بِاللَّهِ", "مِنَ", "الشَّيْطَانِ", "الرَّجِيمِ"]
        let preamble = istiadha + Q.texts(Q.flat(1, 1)..<Q.flat(1, 2))
        let t = TrackerScript()
        feedUntilLastWord(t, preamble, hidden: [Q.flat(1, 1), Q.flat(27, 30)])
        var b = 1 + preamble.count
        t.onLocating(.asr(final: [r(start, b)]))
        t.onLocating(.asr(final: [r(start + 1, b + 1)]))
        b += 2
        t.on(.asr(final: [r(start + 2, b)]), cursor: start + 3, mistakes: [], attempts: [],
             status: [start: .correct, start + 2: .correct, Q.flat(1, 1): .shown])
        XCTAssertEqual(t.snap.bound, start, "bound is the passage, not the basmala's ayah")
    }

    func testEndWhileLocatingFinishesWithNothingAttempted() {
        let start = Q.flat(55, 13)
        let t = TrackerScript()
        t.onLocating(.asr(final: [r(start, 1)]))
        t.apply(.end)
        XCTAssertEqual(t.snap.phase, .finished)
        XCTAssertEqual(t.snap.mistakeCount, 0)
        XCTAssertEqual(t.snap.accuracy, 0)
        XCTAssertEqual(t.snap.status(of: start), .shown)
        XCTAssertEqual(t.snap.status(of: 0), .shown)
    }
}
