import XCTest
@testable import Quran

/// Standard strictness (#43): a wrong word goes red and the cursor moves on. Strict is covered by every other tracker test.
final class TrackerStandardTests: TrackerTestCase {
    private let c = Q.flat(32, 4, 3)  // «خَلَقَ»
    private let wrong = "خَلِ"

    private func run(_ level: StrictnessLevel, _ build: (Int) -> [TrackerEvent]) -> TrackerSnapshot {
        var config = TrackerConfig()
        config.strictness = level
        let t = session(lockAt: Q.flat(32, 3), cursorAt: c, config: config)
        for event in build(t.block) { t.apply(event) }
        t.apply(.end)
        return t.snap
    }

    private func finals(_ words: [ASRWord]) -> [TrackerEvent] { [.asr(final: words)] }

    /// Nothing changes unless standard is asked for.
    func testStrictIsTheDefault() {
        XCTAssertEqual(TrackerConfig().strictness, .strict)
        XCTAssertEqual(TrackerConfig.live.strictness, .strict)
    }

    func testWrongWordGoesRedAndCursorMovesOn() {
        let s = run(.standard) { b in finals([word(wrong, b), r(c + 1, b + 1), r(c + 2, b + 2)]) }
        XCTAssertEqual(s.committed.mistakeWords, [c])
        XCTAssertEqual(s.committed.revealed.intersection([c + 1, c + 2]), [c + 1, c + 2])
        XCTAssertEqual(s.committed.cursor, c + 3)
    }

    func testStrictStaysOnTheWrongWord() {
        let s = run(.strict) { b in finals([word(wrong, b), r(c + 1, b + 1), r(c + 2, b + 2)]) }
        XCTAssertEqual(s.committed.mistakeWords, [c])
        XCTAssertEqual(s.committed.cursor, c)
    }

    /// The wrong word and then the right one: the word is correct after mistake, the cursor does not go back or on twice.
    func testRetryOfTheWrongWordCountsAndKeepsTheCursor() {
        let s = run(.standard) { b in finals([word(wrong, b), r(c, b + 1), r(c + 1, b + 2)]) }
        XCTAssertEqual(s.committed.mistakeWords, [c])
        XCTAssertTrue(s.committed.revealed.contains(c))
        XCTAssertEqual(s.committed.cursor, c + 2)
        XCTAssertEqual(s.statuses[c], .correctAfterMistake)
    }

    /// The wrong word came out as three wrong tokens: saying it again still counts, no need to go back a word.
    func testRetryAfterSeveralWrongTokensCounts() {
        let s = run(.standard) { b in finals([word(wrong, b), word("ظظ", b + 1), word("ظظظ", b + 2), r(c, b + 3), r(c + 3, b + 4)]) }
        XCTAssertTrue(s.committed.revealed.contains(c))
        XCTAssertEqual(s.statuses[c], .correctAfterMistake)
    }

    func testRetryWithStrayPrefixGluedCounts() {
        let s = run(.standard) { b in finals([word(wrong, b), word("عَنْ" + Q.text(c), b + 1), r(c + 1, b + 2)]) }
        XCTAssertEqual(s.committed.mistakeWords, [c])
        XCTAssertTrue(s.committed.revealed.contains(c))
        XCTAssertEqual(s.committed.cursor, c + 2)
    }

    /// 11:14 is written «فَإِلَّمْ» but said (and transcribed) as two words «فَإِنْ لَمْ»: that is the word said, not a mistake.
    func testFaInLamIsTheAssimilatedFirstWordOf11_14() {
        for level in [StrictnessLevel.strict, .standard] {
            var config = TrackerConfig()
            config.strictness = level
            let first = Q.flat(11, 14, 1)
            let t = session(lockAt: Q.flat(11, 13), cursorAt: first, config: config)
            let b = t.block
            for event in [TrackerEvent.asr(final: [word("فَإِنْ", b), word("لَمْ", b + 1), r(first + 1, b + 2), r(first + 2, b + 3)])] { t.apply(event) }
            t.apply(.end)
            XCTAssertTrue(t.snap.committed.mistakeWords.isEmpty, "\(level)")
            XCTAssertTrue(t.snap.committed.revealed.contains(first), "\(level)")
            XCTAssertEqual(t.snap.committed.cursor, first + 3, "\(level)")
        }
    }

    /// 11:26 is «أَنْ لَا» but said «أَلَّا» (nun assimilated): the merged word is both words said, not a mistake.
    func testMergedPronunciationIsBothWords() {
        let first = Q.flat(11, 26, 1)
        XCTAssertEqual(Q.text(first), "أَنْ")
        for level in [StrictnessLevel.strict, .standard] {
            var config = TrackerConfig()
            config.strictness = level
            let t = session(lockAt: Q.flat(11, 25), cursorAt: first, config: config)
            let b = t.block
            t.apply(.asr(final: [word("أَلَّا", b), r(first + 2, b + 1), r(first + 3, b + 2)]))
            t.apply(.end)
            XCTAssertTrue(t.snap.committed.mistakeWords.isEmpty, "\(level)")
            XCTAssertEqual(t.snap.committed.cursor, first + 4, "\(level)")
        }
    }

    /// 12:45 «وَقَالَ ٱلَّذِى نَجَا مِنْهُمَا»: heard «الَّذِينَ جَا», the nun of نَجَا stuck to the word before it.
    func testNunOfNextWordHeardOnPreviousWord() {
        let first = Q.flat(12, 45, 1)
        XCTAssertEqual(Q.text(first + 2), "نَجَا")
        for level in [StrictnessLevel.strict, .standard] {
            for rest in [[word("جَا", 0)], []] {
                var config = TrackerConfig()
                config.strictness = level
                let t = session(lockAt: Q.flat(12, 44), cursorAt: first, config: config)
                let b = t.block
                let tail = rest.isEmpty ? [r(first + 2, b + 2)] : [word("جَا", b + 2)]
                t.apply(.asr(final: [r(first, b), word("الَّذِينَ", b + 1)] + tail + [r(first + 3, b + 3)]))
                t.apply(.end)
                XCTAssertTrue(t.snap.committed.mistakeWords.isEmpty, "\(level)")
                XCTAssertEqual(t.snap.committed.cursor, first + 4, "\(level)")
            }
        }
    }

    /// The same, as it arrives live: «الَّذِينَ» first tentative (revealed live), then final while «جَا» is still tentative.
    func testGluedNunSurvivesTheWordBeingCommitted() {
        let first = Q.flat(12, 45, 1)
        let t = session(lockAt: Q.flat(12, 44), cursorAt: first, config: TrackerConfig())
        let b = t.block
        let dhina = word("الَّذِينَ", b + 1)
        t.apply(.asr(tentative: [r(first, b), dhina]))
        t.apply(.asr(tentative: [r(first, b), dhina, word("جَا", b + 2)]))
        t.apply(.asr(final: [r(first, b), dhina], tentative: [word("جَا", b + 2), r(first + 3, b + 3)]))
        t.apply(.asr(final: [word("جَا", b + 2)], tentative: [r(first + 3, b + 3)]))
        t.apply(.end)
        XCTAssertTrue(t.snap.committed.mistakeWords.isEmpty, "\(t.snap.committed.mistakeWords)")
    }

    /// The glued letter must be the next word's: «الَّذِينَ» before a word that does not start with ن is a wrong word.
    func testGluedLetterThatIsNotTheNextWordsIsAMistake() {
        let first = Q.flat(12, 45, 1)
        let t = session(lockAt: Q.flat(12, 44), cursorAt: first, config: TrackerConfig())
        let b = t.block
        t.apply(.asr(final: [r(first, b), word("الَّذِينَ", b + 1), word("مِنْهُمَا", b + 2)]))
        t.apply(.end)
        XCTAssertFalse(t.snap.committed.mistakeWords.isEmpty)
    }

    /// A wrong word still red only because the model has not finished it must not show until it has stayed red a block.
    func testLiveRedWaitsForAConfirmingBlock() {
        var config = TrackerConfig.live
        config.strictness = .standard
        let first = Q.flat(12, 45, 1)
        let t = session(lockAt: Q.flat(12, 44), cursorAt: first, config: config)
        let b = t.block
        t.apply(.asr(tentative: [word("نَصَرَ", b), r(first + 1, b + 1)]))
        XCTAssertNotEqual(t.snap.status(of: first), .mistakeLive, "just turned red")
        t.apply(.clock((b + 3) * blockSamples))
        XCTAssertEqual(t.snap.status(of: first), .mistakeLive, "stayed red a block")
    }

    func testMerged() {
        for (a, b, m) in [("أَنْ", "لَا", "أَلَّا"), ("مِنْ", "مَا", "مِمَّا"), ("أَمْ", "مَنْ", "أَمَّنْ")] {
            XCTAssertEqual(ArabicMatch.merged(ArabicMatch.parse(a), ArabicMatch.parse(b)), ArabicMatch.parse(m), a)
        }
        XCTAssertNil(ArabicMatch.merged(ArabicMatch.parse("مِنْ"), ArabicMatch.parse("رَبِّهِمْ")))
    }

    func testUnmerged() {
        for (written, said) in [("أَلَّا", "أَنْلَا"), ("أَلَّن", "أَنْلَن"), ("مِمَّا", "مِنْمَا"), ("مِّمَّن", "مِنْمَن"), ("عَمَّا", "عَنْمَا"),
                                ("أَمَّن", "أَمْمَن"), ("فَإِلَّمْ", "فَإِنْلَمْ")] {
            XCTAssertEqual(ArabicMatch.unmerged(ArabicMatch.parse(written)), ArabicMatch.parse(said), written)
        }
        for plain in ["إِلَّا", "اللَّهَ", "الَّذِينَ", "قَالَ", "عَمَلٌ"] { XCTAssertNil(ArabicMatch.unmerged(ArabicMatch.parse(plain)), plain) }
    }

    /// The next word said instead of this one: this one is red, the heard one is right, no second red.
    func testSkippedWordIsRedAndTheHeardWordCounts() {
        let s = run(.standard) { b in finals([r(c + 1, b), r(c + 2, b + 1)]) }
        XCTAssertEqual(s.committed.mistakeWords, [c])
        XCTAssertEqual(s.committed.revealed.intersection([c + 1, c + 2]), [c + 1, c + 2])
        XCTAssertEqual(s.committed.cursor, c + 3)
    }

    /// Two words left out, then the run continues: both are red, and it lines up again at once (the next token confirms).
    func testTwoSkippedWordsRealign() {
        let s = run(.standard) { b in finals([r(c + 2, b), r(c + 3, b + 1), r(c + 4, b + 2)]) }
        XCTAssertEqual(s.committed.mistakeWords, [c, c + 1])
        XCTAssertEqual(s.committed.revealed.intersection([c + 2, c + 3, c + 4]), [c + 2, c + 3, c + 4])
        XCTAssertEqual(s.committed.cursor, c + 5)
    }

    /// Four words left out is too far to trust one token: wrong words, one red per token, no skip-ahead.
    func testFourSkippedWordsDoNotJump() {
        let s = run(.standard) { b in finals([r(c + 4, b), r(c + 5, b + 1)]) }
        XCTAssertEqual(s.committed.mistakeWords, [c])  // the second token is one more try at the same word
        XCTAssertFalse(s.committed.revealed.contains(c + 4))
    }

    /// One wrong word then a right run: exactly one mistake, not a cascade.
    func testNoCascadeAfterOneWrongWord() {
        let s = run(.standard) { b in finals([word(wrong, b)] + (1...4).map { r(c + $0, b + $0) }) }
        XCTAssertEqual(s.committed.mistakeWords, [c])
        XCTAssertEqual(s.committed.cursor, c + 5)
    }

    /// Two garbled tries at one word, then it said right and the next word: one mistake, on that word only.
    func testTwoWrongTriesAtOneWordAreOneMistake() {
        let s = run(.standard) { b in finals([word(wrong, b), word("نَصَرَ", b + 1), r(c, b + 2), r(c + 1, b + 3)]) }
        XCTAssertEqual(s.committed.mistakeWords, [c])
        XCTAssertEqual(s.committed.cursor, c + 2)
        XCTAssertEqual(s.committed.attempts.map(\.flat), [c, c])
        XCTAssertEqual(s.statuses[c + 1], .correct)
    }

    /// A long run of wrong words never stalls the cursor: only one extra token is absorbed per red word.
    func testRunOfWrongWordsDoesNotStall() {
        let junk = ["نَصَرَ", "ضَرَبَ", "جَلَسَ", "فَتَحَ", "كَتَبَ", "شَرِبَ"]
        let s = run(.standard) { b in finals(junk.enumerated().map { word($1, b + $0) } + [r(c + 6, b + 6), r(c + 7, b + 7)]) }
        XCTAssertEqual(s.committed.cursor, c + 8)
        XCTAssertEqual(s.committed.mistakeWords, Set(c..<(c + 6)))
        XCTAssertTrue(s.committed.revealed.isSuperset(of: [c + 6, c + 7]))
    }

    /// The same two tries, then the next word without retrying the first: still just the one mistake.
    func testTwoWrongTriesThenTheNextWord() {
        let s = run(.standard) { b in finals([word(wrong, b), word("نَصَرَ", b + 1), r(c + 1, b + 2), r(c + 2, b + 3)]) }
        XCTAssertEqual(s.committed.mistakeWords, [c])
        XCTAssertEqual(s.committed.cursor, c + 3)
    }

    /// A garbled token and then the word after the next: the garbled one was a try at the first word, the word in between was left out.
    func testTwoWrongWordsAreTwoMistakes() {
        let s = run(.standard) { b in finals([word(wrong, b), word("نَصَرَ", b + 1), r(c + 2, b + 2)]) }
        XCTAssertEqual(s.committed.mistakeWords, [c, c + 1])
        XCTAssertEqual(s.committed.cursor, c + 3)
    }

    /// Accuracy counts the red word as wrong in standard too.
    func testAccuracyCountsTheRedWord() {
        let s = run(.standard) { b in finals([word(wrong, b), r(c + 1, b + 1)]) }
        XCTAssertEqual(s.mistakeCount, 1)
        XCTAssertLessThan(s.accuracy, 1)
    }

    /// A growing word (a fragment of the cursor word) is never red, in either level.
    func testFragmentIsNotRedInStandard() {
        let s = run(.standard) { b in [.asr(tentative: [word("خَ", b)])] }
        XCTAssertEqual(s.committed.mistakeWords, [])
    }
}
