import XCTest
@testable import Quran

/// Audio offsets of committed words (#19): flat -> sample, in the recording's timeline (16 kHz from session start).
final class WordOffsetTests: XCTestCase {
    private let start = Q.flat(32, 2)

    private func locked(strictness: StrictnessLevel = .strict) -> RecitationTracker {
        var t = RecitationTracker(reference: Q.reference, config: TrackerConfig(strictness: strictness))
        t.asr(ASRUpdate(windowID: 0, windowStart: 0, final: (0..<3).map { word(Q.text(start + $0), 1 + $0) }, tentative: []))
        t.clock(20 * blockSamples)
        t.asr(ASRUpdate(windowID: 0, windowStart: 0, final: [], tentative: []))
        return t
    }

    func testEmptyUntilCommitted() {
        XCTAssertEqual(RecitationTracker(reference: Q.reference).snapshot.committed.offsets, [:])
    }

    /// Every committed word is stamped with its ASR word's start; times never go backwards and stay inside the audio.
    func testCommittedWordsGetTheirWordTime() {
        let t = locked()
        let offsets = t.snapshot.committed.offsets
        XCTAssertEqual(offsets.count, 3)
        for i in 0..<3 { XCTAssertEqual(offsets[start + i], word(Q.text(start + i), 1 + i).start) }
        let times = offsets.sorted { $0.key < $1.key }.map(\.value)
        XCTAssertEqual(times, times.sorted(), "monotonic in word order")
        XCTAssertLessThanOrEqual(times.last!, t.snapshot.committed.endSample)
    }

    func testWrongWordOffsetIsItsAttemptTime() {
        var t = locked()
        let c = start + 3
        t.asr(ASRUpdate(windowID: 0, windowStart: 0, final: [word("نَصَرَ", 30)], tentative: []))
        t.clock(40 * blockSamples)
        t.asr(ASRUpdate(windowID: 0, windowStart: 0, final: [], tentative: []))
        let s = t.snapshot.committed
        XCTAssertEqual(s.mistakeWords, [c])
        XCTAssertEqual(s.offsets[c], s.attempts.first?.start)
    }

    func testStickySkipSharesResolvingTime() {
        var t = locked(strictness: .standard)
        let c = start + 3
        let tentative = word(Q.text(c + 1), 30)
        t.asr(ASRUpdate(windowID: 0, windowStart: 0, final: [], tentative: [tentative]))
        XCTAssertEqual(t.snapshot.cursor, c + 2)
        XCTAssertNil(t.snapshot.committed.offsets[c])

        let revised = word("نَصَرَ", 31)
        t.asr(ASRUpdate(windowID: 0, windowStart: 0, final: [revised], tentative: []))
        t.end()
        let committed = t.snapshot.committed
        XCTAssertEqual(committed.cursor, c + 2)
        XCTAssertTrue(committed.mistakeWords.contains(c))
        XCTAssertTrue(committed.revealed.contains(c + 1))
        XCTAssertEqual(committed.offsets[c], revised.start)
        XCTAssertEqual(committed.offsets[c + 1], revised.start)
    }

    func testCorrectRetryKeepsWrongAttemptTime() {
        var t = locked()
        let c = start + 3
        let wrong = word("نَصَرَ", 30)
        t.asr(ASRUpdate(windowID: 0, windowStart: 0, final: [wrong, word(Q.text(c), 31)], tentative: []))
        t.end()
        XCTAssertTrue(t.snapshot.committed.revealed.contains(c))
        XCTAssertEqual(t.snapshot.committed.cursor, c + 1)
        XCTAssertEqual(t.snapshot.status(of: c), .correctAfterMistake)
        XCTAssertEqual(t.snapshot.committed.offsets[c], wrong.start)
    }

    func testHintKeepsItsClockTimeAfterRecitation() {
        var t = locked()
        let c = start + 3
        let hintTime = 25 * blockSamples
        t.clock(hintTime)
        t.hint(c)
        t.asr(ASRUpdate(windowID: 0, windowStart: 0, final: [word(Q.text(c), 30)], tentative: []))
        t.end()
        XCTAssertTrue(t.snapshot.committed.revealed.contains(c))
        XCTAssertEqual(t.snapshot.committed.offsets[c], hintTime)
    }

    /// First stamp wins: a later replay or repeat never moves a word.
    func testOffsetsNeverChange() {
        var t = locked()
        let before = t.snapshot.committed.offsets
        t.asr(ASRUpdate(windowID: 0, windowStart: 0, final: [word(Q.text(start + 3), 30)], tentative: []))
        t.clock(40 * blockSamples)
        t.asr(ASRUpdate(windowID: 0, windowStart: 0, final: [], tentative: []))
        let after = t.snapshot.committed.offsets
        for (k, v) in before { XCTAssertEqual(after[k], v) }
        XCTAssertNotNil(after[start + 3])
    }
}
