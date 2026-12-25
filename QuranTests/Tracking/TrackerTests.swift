import XCTest
@testable import Quran

final class TrackerTests: TrackerTestCase {
    /// A confident word that is nothing like any word near these passages.
    private let junk = "نَصَرَ"
    private let junk2 = "ضَرَبَ"

    /// Bound at 32:3, cursor on «خَلَقَ» (32:4 word 3), empty tail.
    private func atKhalaqa(config: TrackerConfig = TrackerConfig(), file: StaticString = #filePath, line: UInt = #line) -> (TrackerScript, Int) {
        let c = Q.flat(32, 4, 3)
        XCTAssertEqual(Q.text(c), "خَلَقَ", file: file, line: line)
        return (session(lockAt: Q.flat(32, 3), cursorAt: c, config: config, file: file, line: line), c)
    }

    /// Bound at 1:2, cursor on «الرَّحِيمِ» (1:3 word 2), empty tail; the next word is «مَالِكِ».
    private func atRahim(file: StaticString = #filePath, line: UInt = #line) -> (TrackerScript, Int) {
        let c = Q.flat(1, 3, 2)
        XCTAssertEqual(Q.text(c), "الرَّحِيمِ", file: file, line: line)
        return (session(lockAt: Q.flat(1, 2), cursorAt: c, file: file, line: line), c)
    }

    /// Bound at 32:4, its first ten words recited, cursor on «ثُمَّ».
    private func in32_4(file: StaticString = #filePath, line: UInt = #line) -> (TrackerScript, f: Int, c: Int) {
        let f = Q.flat(32, 4)
        let c = f + 10
        XCTAssertEqual(Q.text(c), "ثُمَّ", file: file, line: line)
        return (session(lockAt: f, cursorAt: c, file: file, line: line), f, c)
    }

    private let rahimStop = "الرَّحِيمْ"
    private let window15s = Window(id: 1, start: 15 * 16000)
    private let window25s = Window(id: 2, start: 25 * 16000)

    // MARK: - Restarting a word

    func testRestart_FragmentSilenceWord() {
        let (t, c) = atKhalaqa()
        let b = t.block
        let fragment = word("خَلْ", b)
        t.on(.asr(tentative: [fragment]), cursor: c, mistakes: [], attempts: [], status: [c: .hidden], committedCursor: c)
        t.on(silence(after: b, ms: 300), cursor: c, mistakes: [], attempts: [], status: [c: .hidden], committedCursor: c)
        t.on(.asr(tentative: [fragment, r(c, b + 2)]), cursor: c + 1, mistakes: [], attempts: [], status: [c: .correct], committedCursor: c)
        t.on(.asr(final: [fragment], tentative: [r(c, b + 2)]), cursor: c + 1, mistakes: [], attempts: [], status: [c: .correct], committedCursor: c)
        t.on(.asr(final: [r(c, b + 2)], tentative: [r(c + 1, b + 3)]), cursor: c + 2, mistakes: [], attempts: [],
             status: [c: .correct, c + 1: .correct], committedCursor: c + 1, endSample: (b + 2) * blockSamples)
    }

    func testRestart_TwoFragmentsThenWord() {
        let (t, c) = atKhalaqa()
        let b = t.block
        let first = word("خَلْ", b), second = word("خَلْ", b + 1)
        t.on(.asr(tentative: [first]), cursor: c, mistakes: [], attempts: [], status: [c: .hidden], committedCursor: c)
        t.on(.asr(tentative: [first, second]), cursor: c, mistakes: [], attempts: [], status: [c: .hidden], committedCursor: c)
        t.on(.asr(tentative: [first, second, r(c, b + 2)]), cursor: c + 1, mistakes: [], attempts: [], status: [c: .correct], committedCursor: c)
        t.on(.asr(final: [first, second, r(c, b + 2)], tentative: [r(c + 1, b + 3)]), cursor: c + 2, mistakes: [], attempts: [],
             status: [c: .correct, c + 1: .correct], committedCursor: c + 1)
    }

    func testRestart_WrongVowelIsAMistake() {
        let (t, c) = atKhalaqa()
        let b = t.block
        let wrong = word("خَلِ", b)
        t.on(.asr(tentative: [wrong]), cursor: c, mistakes: [], attempts: [], status: [c: .mistakeLive], committedCursor: c)
        t.on(.asr(final: [wrong], tentative: [r(c, b + 1)]), cursor: c + 1, mistakes: [c], attempts: [attempt(c, wrong)],
             status: [c: .correctAfterMistake], committedCursor: c)
    }

    /// A wrong last word waits as pending until it is decidable, then goes red; a later word decides it at once.
    func testHoldLastRed_WrongWordWaitsForTheClock() {
        var config = TrackerConfig()
        config.holdLastRed = true
        let (t, c) = atKhalaqa(config: config)
        let b = t.block
        t.on(.asr(tentative: [word(junk, b)]), cursor: c, mistakes: [], attempts: [], status: [c: .pending], committedCursor: c)
        t.on(.clock((b + 8) * blockSamples), cursor: c, mistakes: [], attempts: [], status: [c: .mistakeLive], committedCursor: c)
    }

    func testRestart_FragmentThenNextWordIsASkip() {
        let (t, c) = atKhalaqa()
        let b = t.block
        let fragment = word("خَلْ", b), next = r(c + 1, b + 1)
        t.on(.asr(tentative: [fragment]), cursor: c, mistakes: [], attempts: [], status: [c: .hidden], committedCursor: c)
        t.on(.asr(tentative: [fragment, next]), cursor: c, mistakes: [], attempts: [], status: [c: .mistakeLive, c + 1: .hidden], committedCursor: c)
        t.on(.asr(final: [fragment, next], tentative: [r(c + 2, b + 2)]), cursor: c, mistakes: [c], attempts: [attempt(c, next)],
             status: [c: .mistakeCommitted, c + 1: .hidden, c + 2: .hidden], committedCursor: c)
    }

    /// The whole letters with no final mark isn't a fragment any more: it's a stop form, so it waits.
    func testRestart_GrowingTailIsNeverRed() {
        let (t, c) = atKhalaqa()
        let b = t.block
        t.on(.asr(tentative: [word("خَ", b)]), cursor: c, mistakes: [], attempts: [], status: [c: .hidden], committedCursor: c)
        t.on(.asr(tentative: [word("خَلَ", b)]), cursor: c, mistakes: [], attempts: [], status: [c: .hidden], committedCursor: c)
        t.on(.asr(tentative: [word("خَلَق", b)]), cursor: c, mistakes: [], attempts: [], status: [c: .pending], committedCursor: c)
        t.on(.asr(tentative: [r(c, b)]), cursor: c + 1, mistakes: [], attempts: [], status: [c: .correct], committedCursor: c)
        t.on(.asr(final: [r(c, b)], tentative: [word("السَّ", b + 1)]), cursor: c + 1, mistakes: [], attempts: [],
             status: [c: .correct, c + 1: .hidden], committedCursor: c + 1)
    }

    func testRestart_GluedFragmentAndWord() {
        let (t, c) = atKhalaqa()
        let b = t.block
        let glued = word("خَلَخَلَقَ", b)
        t.on(.asr(tentative: [glued]), cursor: c + 1, mistakes: [], attempts: [], status: [c: .correct], committedCursor: c)
        t.on(.asr(final: [glued], tentative: [r(c + 1, b + 1)]), cursor: c + 2, mistakes: [], attempts: [],
             status: [c: .correct, c + 1: .correct], committedCursor: c + 1)
    }

    func testRestart_GluedWithWrongFragmentIsRed() {
        let (t, c) = atKhalaqa()
        // Wrong start, corrected at once: red, but the word counts as said and the cursor goes on.
        t.on(.asr(tentative: [word("خَلِخَلَقَ", t.block)]), cursor: c + 1, mistakes: [], attempts: [], status: [c: .correct, c + 1: .hidden], committedCursor: c)
    }

    func testRestart_GluedWithWrongEndingFollowedByNextWordIsRed() {
        let (t, c) = atKhalaqa()
        let b = t.block
        let glued = word("خَلَخَلَقُ", b), next = r(c + 1, b + 1)
        t.on(.asr(tentative: [glued, next]), cursor: c, mistakes: [], attempts: [], status: [c: .mistakeLive, c + 1: .hidden], committedCursor: c)
        t.on(.asr(final: [glued], tentative: [next]), cursor: c, mistakes: [c], attempts: [attempt(c, glued)],
             status: [c: .mistakeCommitted, c + 1: .hidden], committedCursor: c)
    }

    /// Issue #118, owner recording (27:49): after a wrong «فَاكْفَ» the retries came back as «عَفَعَقَرُوا», «أَمْفَعَقَرُوا»: the
    /// right word with the tail of the previous attempt glued on. Once the cursor word is red, that counts as the word said.
    func testRecovery_WrongThenCorrectWithStrayPrefixGlued() {
        let (t, c) = atKhalaqa()
        let b = t.block
        let wrong = word("خَلِ", b)
        t.on(.asr(final: [wrong], tentative: [word("عَ" + Q.text(c), b + 1)]), cursor: c + 1, mistakes: [c], attempts: [attempt(c, wrong)],
             status: [c: .correctAfterMistake], committedCursor: c)
    }

    /// Any length of stray leftover counts, while the cursor word is red.
    func testRecovery_LongStrayPrefixes() {
        for stray in ["عَنْأَمْ", "وَعَتَوْاعَنْ", "ظَظظظظظظ"] {
            let (t, c) = atKhalaqa()
            let b = t.block
            let wrong = word("خَلِ", b)
            t.on(.asr(final: [wrong], tentative: [word(stray + Q.text(c), b + 1)]), cursor: c + 1, mistakes: [c], attempts: [attempt(c, wrong)],
                 status: [c: .correctAfterMistake], committedCursor: c)
        }
    }

    /// The same prefixes before a word that was never wrong: a wrong start corrected at once. The word is red, the cursor goes on.
    func testRecovery_StrayPrefixOnAFreshWordIsRedAndContinues() {
        for stray in ["عَ", "عَنْأَمْ", "وَعَتَوْاعَنْ"] {
            let (t, c) = atKhalaqa()
            let glued = word(stray + Q.text(c), t.block)
            t.on(.asr(tentative: [glued]), cursor: c + 1, mistakes: [], attempts: [], status: [c: .correct], committedCursor: c)
        }
    }

    /// Owner recording (15:25): «لَهُوَ» for «هُوَ» went red live, then the replays took the live reveal for a clean one and it was saved as correct.
    func testWrongStartHeardLiveIsStillRedOnceCommitted() {
        let c = Q.flat(15, 25, 3)
        XCTAssertEqual(Q.text(c), "هُوَ")
        for level in StrictnessLevel.allCases {
            var config = TrackerConfig()
            config.strictness = level
            let t = session(lockAt: Q.flat(15, 24), cursorAt: c, config: config)
            let b = t.block
            let wrong = word("لَهُوَ", b), next = r(c + 1, b + 1)
            t.apply(.asr(tentative: [word("لَه", b)]))
            t.apply(.asr(tentative: [wrong, word("ي", b + 1)]))
            t.apply(.clock((b + 1) * blockSamples))
            t.apply(.asr(final: [wrong], tentative: [next]))
            t.apply(.asr(final: [next]))
            t.apply(.end)
            XCTAssertEqual(t.snap.committed.mistakeWords, [c], "\(level)")
            XCTAssertEqual(t.snap.committed.attempts, [attempt(c, wrong)], "\(level)")
            XCTAssertEqual(t.snap.committed.cursor, c + 2, "\(level)")
        }
    }

    /// The same with the final vowel lost at a dip in the voice, and the next word timed inside that dip: the stop heard live still counts.
    func testWrongStartAtADipIsStillRedOnceCommitted() {
        let c = Q.flat(15, 25, 3)
        let t = session(lockAt: Q.flat(15, 24), cursorAt: c)
        let b = t.block
        let wrong = word("لَهُو", b), next = r(c + 1, b + 1)
        t.apply(.asr(tentative: [wrong]))
        t.apply(silence(after: b, ms: 600))
        t.apply(.asr(final: [wrong], tentative: [next]))
        t.apply(.asr(final: [next]))
        t.apply(.end)
        XCTAssertEqual(t.snap.committed.mistakeWords, [c])
        XCTAssertEqual(t.snap.committed.cursor, c + 2)
    }

    /// Right words glued into one token are not a wrong start, whether or not the word was revealed live before the token grew.
    func testGluedRightWordsAreNotAWrongStart() {
        let hu = Q.flat(15, 25, 3), lam = Q.flat(96, 5, 4)
        XCTAssertEqual(Q.texts(lam..<lam + 2), ["لَمْ", "يَعْلَمْ"])
        let cases = [(Q.flat(15, 24), hu, Q.text(hu) + Q.text(hu), hu + 1), (Q.flat(15, 24), hu, Q.text(hu - 1) + Q.text(hu), hu + 1),
                     (Q.flat(96, 3), lam, Q.text(lam) + Q.text(lam + 1), lam + 2)]
        for level in StrictnessLevel.allCases {
            for (start, c, glued, after) in cases {
                for live in [true, false] {
                    var config = TrackerConfig()
                    config.strictness = level
                    let t = session(lockAt: start, cursorAt: c, config: config)
                    let b = t.block
                    if live { t.apply(.asr(tentative: [r(c, b)])) }
                    t.apply(.asr(final: [word(glued, b)], tentative: [r(after, b + 1)]))
                    t.apply(.end)
                    XCTAssertEqual(t.snap.committed.mistakeWords, [], "\(glued) live \(live) \(level)")
                    XCTAssertEqual(t.snap.committed.cursor, after + 1, "\(glued) live \(live) \(level)")
                }
            }
        }
    }

    /// The word itself said wrong and then right in one token is still a mistake.
    func testGluedWrongVowelThenRightIsRed() {
        let c = Q.flat(15, 25, 3)
        let t = session(lockAt: Q.flat(15, 24), cursorAt: c)
        t.apply(.asr(final: [word("هِوَهُوَ", t.block), r(c + 1, t.block + 1)]))
        t.apply(.end)
        XCTAssertEqual(t.snap.committed.mistakeWords, [c])
    }

    /// After a red word, a restart of the next word and a right retry seen live first carry no word: History must not draw them red.
    func testHeardRestartAndLiveRetryCarryNoWord() {
        let (t, c) = atKhalaqa()
        let b = t.block
        t.apply(.asr(final: [word(junk, b)], tentative: [r(c, b + 1)]))
        t.apply(.asr(final: [r(c, b + 1), word("السَّ", b + 2), r(c + 1, b + 3)]))
        t.apply(.end)
        XCTAssertEqual(t.snap.heard.suffix(4).map(\.flat), [c, -1, -1, c + 1])
        var config = TrackerConfig()
        config.strictness = .standard
        let s = session(lockAt: Q.flat(32, 3), cursorAt: c, config: config)
        let d = s.block
        s.apply(.asr(final: [word(junk, d)], tentative: [r(c, d + 1)]))
        s.apply(.asr(final: [r(c, d + 1), r(c + 1, d + 2)]))
        s.apply(.end)
        XCTAssertEqual(s.snap.heard.suffix(3).map(\.flat), [c, -1, c + 1])
    }

    /// What was said is all in the heard list: the opening words, a verse said again, the same word twice, a retry.
    func testHeardKeepsRepeatsAndRetries() {
        let c = Q.flat(76, 16)
        XCTAssertEqual(Q.text(c), "قَوَارِيرَ")
        let t = session(lockAt: Q.flat(76, 15), cursorAt: c)
        let b = t.block
        XCTAssertEqual(t.snap.heard.map(\.flat), Array(Q.flat(76, 15)..<c))
        let said = [r(c, b), r(c, b + 1), r(c + 1, b + 2), word(junk, b + 3), r(c + 2, b + 4), r(c + 1, b + 5), r(c + 2, b + 6)]
        t.apply(.asr(final: said))
        t.apply(.end)
        let heard = t.snap.heard.suffix(said.count)
        XCTAssertEqual(heard.map(\.heard), said.map(\.text))
        XCTAssertEqual(heard.map(\.flat), [c, -1, c + 1, c + 2, -1, -1, -1])
        XCTAssertEqual(t.snap.committed.mistakeWords, [c + 2])
        XCTAssertEqual(t.snap.committed.cursor, c + 3)
    }

    /// A red cursor word and a token that ends in a different word: still a mistake, no skip.
    func testRecovery_TailMustBeTheCursorWord() {
        let (t, c) = atKhalaqa()
        let b = t.block
        let wrong = word("خَلِ", b)
        let glued = word("عَ" + Q.text(c + 1), b + 1)
        t.on(.asr(final: [wrong], tentative: [glued]), cursor: c, mistakes: [c], attempts: [attempt(c, wrong)], status: [c: .mistakeCommitted], committedCursor: c)
    }

    /// The leftover is itself the next word: that is a skip, not a stray.
    func testRecovery_PrefixThatIsTheNextWordIsNotAccepted() {
        let (t, c) = atKhalaqa()
        let b = t.block
        let wrong = word("خَلِ", b)
        let glued = word(Q.text(c + 1) + Q.text(c), b + 1)
        t.on(.asr(final: [wrong], tentative: [glued]), cursor: c, mistakes: [c], attempts: [attempt(c, wrong)], status: [c: .mistakeCommitted], committedCursor: c)
    }

    func testRestart_PrefixWhileStartingARepeatIsNotRed() {
        let (t, c) = atKhalaqa()
        let b = t.block
        let f = Q.flat(32, 4)
        let prefix = word("اللَّ", b)
        t.on(.asr(tentative: [prefix]), cursor: c, mistakes: [], attempts: [], status: [c: .hidden], committedCursor: c)
        t.on(.asr(tentative: [prefix, r(f, b + 1)]), cursor: c, mistakes: [], attempts: [], status: [c: .hidden], committedCursor: c)
        t.on(.asr(tentative: [prefix, r(f, b + 1), r(f + 1, b + 2)]), cursor: c, mistakes: [], attempts: [], status: [c: .hidden], committedCursor: c)
        t.on(.asr(final: [prefix, r(f, b + 1), r(f + 1, b + 2)], tentative: [r(c, b + 3)]), cursor: c + 1, mistakes: [], attempts: [],
             status: [c: .correct, f: .correct], committedCursor: c)
    }

    func testFragmentOfAWordBeforeTheBoundIsRed() {
        let (t, c) = atKhalaqa()
        XCTAssertEqual(Q.text(Q.flat(32, 2)), "تَنْزِيلُ")
        t.on(.asr(tentative: [word("تَنْ", t.block)]), cursor: c, mistakes: [], attempts: [], status: [c: .mistakeLive], committedCursor: c)
    }

    // MARK: - Retract-and-correct, sticky

    func testRetractAndCorrect_RedVanishesAndLeavesNoTrace() {
        let (t, c) = atKhalaqa()
        let b = t.block
        t.on(.asr(tentative: [word(junk, b)]), cursor: c, mistakes: [], attempts: [], status: [c: .mistakeLive, c + 1: .hidden], committedCursor: c)
        t.on(.asr(tentative: [r(c, b)]), cursor: c + 1, mistakes: [], attempts: [], status: [c: .correct], committedCursor: c)
        t.on(.asr(final: [r(c, b)], tentative: [r(c + 1, b + 1)]), cursor: c + 2, mistakes: [], attempts: [],
             status: [c: .correct, c + 1: .correct], committedCursor: c + 1)
    }

    func testLiveRedsLogNoAttemptsHoweverManyUpdates() {
        let (t, c) = atKhalaqa()
        let b = t.block
        let wrong = word(junk, b)
        for other in [junk2, junk, junk2, junk] {
            t.on(.asr(tentative: [word(other, b)]), cursor: c, mistakes: [], attempts: [], status: [c: .mistakeLive], committedCursor: c)
        }
        t.on(.asr(final: [wrong], tentative: [r(c, b + 1)]), cursor: c + 1, mistakes: [c], attempts: [attempt(c, wrong)],
             status: [c: .correctAfterMistake], committedCursor: c)
    }

    /// Words recited after a wrong one are judged against the stuck word, but the attempt kept for it is the wrong word itself.
    func testWrongWordKeepsItsOwnAttemptWhileRecitingContinues() throws {
        let (t, c) = atKhalaqa()
        let b = t.block
        let wrong = word(junk, b)
        t.apply(.asr(final: [wrong] + (1...3).map { r(c + $0, b + $0) }))
        t.apply(.end)
        XCTAssertEqual(t.snap.cursor, c, "strict: cursor waits")
        XCTAssertEqual(t.snap.committed.attempts.filter { $0.flat == c }.count, 4, "the wrong word and the 3 after it")
        XCTAssertEqual(try XCTUnwrap(MistakeInfo(flat: c, snapshot: t.snap, database: Q.database)).heard, wrong.text)
    }

    /// Wrong A, then wrong B, then the right word: still A.
    func testRetryAfterWrongKeepsTheFirstAttempt() throws {
        let (t, c) = atKhalaqa()
        let b = t.block
        let wrong = word(junk, b)
        t.apply(.asr(final: [wrong, word(junk2, b + 1), r(c, b + 2)]))
        t.apply(.end)
        XCTAssertEqual(t.snap.status(of: c), .correctAfterMistake)
        XCTAssertEqual(try XCTUnwrap(MistakeInfo(flat: c, snapshot: t.snap, database: Q.database)).heard, wrong.text)
    }

    /// Word skipped, the next three recited: the popover says skipped, not «wrong word».
    func testSkippedWordIsShownAsSkippedWhileRecitingContinues() throws {
        let (t, c) = atKhalaqa()
        let b = t.block
        t.apply(.asr(final: (1...3).map { r(c + $0, b + $0) }))
        t.apply(.end)
        let info = try XCTUnwrap(MistakeInfo(flat: c, snapshot: t.snap, database: Q.database))
        XCTAssertEqual(info.reason, .skipped)
        XCTAssertEqual(info.heard, "")
    }

    func testSticky_RevisedToWrongAndPromotedStaysRevealedNothingRecorded() {
        let (t, c) = atKhalaqa()
        let b = t.block
        t.on(.asr(tentative: [r(c, b)]), cursor: c + 1, mistakes: [], attempts: [], status: [c: .correct], committedCursor: c)
        t.on(.asr(tentative: [word("خَلَقُ", b)]), cursor: c + 1, mistakes: [], attempts: [], status: [c: .correct, c + 1: .hidden], committedCursor: c)
        t.on(.asr(tentative: [word(junk, b)]), cursor: c + 1, mistakes: [], attempts: [], status: [c: .correct, c + 1: .hidden], committedCursor: c)
        t.on(.asr(final: [word(junk, b)], tentative: [r(c + 1, b + 1)]), cursor: c + 2, mistakes: [], attempts: [],
             status: [c: .correct, c + 1: .correct], committedCursor: c + 1, endSample: b * blockSamples)
        XCTAssertTrue(t.snap.committed.revealed.contains(c))
    }

    /// A word revealed live is revised into it plus the next one as a single word: both reveal, the next isn't lost.
    func testSticky_RevisionMergingWithNextWordRevealsBoth() {
        let (t, c) = atKhalaqa()
        let b = t.block
        t.on(.asr(tentative: [r(c, b)]), cursor: c + 1, mistakes: [], attempts: [], status: [c: .correct], committedCursor: c)
        t.on(.asr(tentative: [word(Q.text(c) + Q.text(c + 1), b)]), cursor: c + 2, mistakes: [], attempts: [],
             status: [c: .correct, c + 1: .correct], committedCursor: c)
    }

    func testSticky_RevisionIsNotRedWithLaterWordsAfterIt() {
        let (t, c) = atKhalaqa()
        let b = t.block
        t.on(.asr(tentative: [r(c, b)]), cursor: c + 1, mistakes: [], attempts: [], status: [c: .correct], committedCursor: c)
        t.on(.asr(tentative: [word(junk, b), r(c + 1, b + 1)]), cursor: c + 2, mistakes: [], attempts: [],
             status: [c: .correct, c + 1: .correct], committedCursor: c)
    }

    /// The ASR drops a revealed word and the next one takes its ordinal: it must reveal, not be swallowed by sticky.
    func testSticky_RollbackThenNextWordAtTheSameOrdinalReveals() {
        let (t, c) = atKhalaqa()
        let b = t.block
        t.on(.asr(tentative: [r(c, b)]), cursor: c + 1, mistakes: [], attempts: [], status: [c: .correct], committedCursor: c)
        t.on(.asr(tentative: [r(c + 1, b)]), cursor: c + 2, mistakes: [], attempts: [], status: [c: .correct, c + 1: .correct, c + 2: .hidden], committedCursor: c)
        t.on(.asr(final: [r(c + 1, b)], tentative: [r(c + 2, b + 1)]), cursor: c + 3, mistakes: [], attempts: [],
             status: [c: .correct, c + 1: .correct, c + 2: .correct])
    }

    /// Where the cursor sits with the tail gone is open; the reveal isn't.
    func testSticky_ShrinkingTailKeepsReveals() {
        let (t, c) = atKhalaqa()
        let b = t.block
        t.on(.asr(tentative: [r(c, b), r(c + 1, b + 1)]), cursor: c + 2, mistakes: [], attempts: [], status: [c: .correct, c + 1: .correct], committedCursor: c)
        t.on(.asr(tentative: [r(c, b)]), cursor: nil, mistakes: [], attempts: [], status: [c: .correct, c + 1: .correct], committedCursor: c)
        t.on(.asr(tentative: []), cursor: nil, mistakes: [], attempts: [], status: [c: .correct, c + 1: .correct], committedCursor: c)
        t.on(.asr(tentative: [r(c, b), r(c + 1, b + 1), r(c + 2, b + 2)]), cursor: c + 3, mistakes: [], attempts: [],
             status: [c: .correct, c + 1: .correct, c + 2: .correct], committedCursor: c)
    }

    func testSameBlockWords_BothReveal() {
        let (t, c) = atKhalaqa()
        let b = t.block
        t.on(.asr(tentative: [r(c, b)]), cursor: c + 1, mistakes: [], attempts: [], status: [c: .correct], committedCursor: c)
        t.on(.asr(tentative: [r(c, b), r(c + 1, b)]), cursor: c + 2, mistakes: [], attempts: [], status: [c: .correct, c + 1: .correct], committedCursor: c)
        t.on(.asr(tentative: [r(c, b), r(c + 1, b), r(c + 2, b)]), cursor: c + 3, mistakes: [], attempts: [],
             status: [c: .correct, c + 1: .correct, c + 2: .correct], committedCursor: c)
        t.on(.asr(final: [r(c, b), r(c + 1, b)], tentative: [r(c + 2, b)]), cursor: c + 3, mistakes: [], attempts: [],
             status: [c: .correct, c + 1: .correct, c + 2: .correct], committedCursor: c + 2, endSample: b * blockSamples)
    }

    func testSameBlockWords_SecondAfterFirstIsCommitted() {
        let (t, c) = atKhalaqa()
        let b = t.block
        t.on(.asr(final: [r(c, b)], tentative: [r(c + 1, b)]), cursor: c + 2, mistakes: [], attempts: [],
             status: [c: .correct, c + 1: .correct], committedCursor: c + 1, endSample: b * blockSamples)
        t.on(.asr(final: [r(c + 1, b)], tentative: [r(c + 2, b)]), cursor: c + 3, mistakes: [], attempts: [],
             status: [c + 1: .correct, c + 2: .correct], committedCursor: c + 2, endSample: b * blockSamples)
    }

    /// 89:21 «دَكًّا دَكًّا»: the second is the expected word, not a repeat of the first.
    func testIdenticalAdjacentWordsBothReveal() {
        let c = Q.flat(89, 21, 5)
        XCTAssertEqual(Q.text(c), Q.text(c + 1))
        let t = session(lockAt: Q.flat(89, 21), cursorAt: c)
        let b = t.block
        t.on(.asr(tentative: [r(c, b)]), cursor: c + 1, mistakes: [], attempts: [], status: [c: .correct, c + 1: .hidden], committedCursor: c)
        t.on(.asr(tentative: [r(c, b), r(c + 1, b + 1)]), cursor: c + 2, mistakes: [], attempts: [], status: [c: .correct, c + 1: .correct], committedCursor: c)
        t.on(.asr(final: [r(c, b), r(c + 1, b + 1)], tentative: [r(c + 2, b + 2)]), cursor: c + 3, mistakes: [], attempts: [],
             status: [c + 1: .correct, c + 2: .correct], committedCursor: c + 2)
    }

    // MARK: - Stop then resume

    func testStopThenResume() {
        let (t, c) = atRahim()
        let b = t.block
        let stopped = word(rahimStop, b)
        t.on(.asr(tentative: [stopped]), cursor: c, mistakes: [], attempts: [], status: [c: .pending], committedCursor: c)
        t.on(silence(after: b, ms: 300), cursor: c + 1, mistakes: [], attempts: [], status: [c: .correct], committedCursor: c)
        t.on(.asr(tentative: [stopped, r(c + 1, b + 2)]), cursor: c + 2, mistakes: [], attempts: [], status: [c: .correct, c + 1: .correct], committedCursor: c)
        t.on(.asr(final: [stopped], tentative: [r(c + 1, b + 2)]), cursor: c + 2, mistakes: [], attempts: [],
             status: [c: .correct, c + 1: .correct], committedCursor: c + 1, endSample: b * blockSamples)
        t.on(.asr(final: [r(c + 1, b + 2)], tentative: [r(c + 2, b + 3)]), cursor: c + 3, mistakes: [], attempts: [],
             status: [c: .correct, c + 1: .correct, c + 2: .correct], committedCursor: c + 2)
    }

    func testShortGapIsNotAStop() {
        let (t, c) = atRahim()
        let b = t.block
        let stopped = word(rahimStop, b), next = r(c + 1, b + 2)
        t.on(.asr(tentative: [stopped]), cursor: c, mistakes: [], attempts: [], status: [c: .pending], committedCursor: c)
        t.on(silence(after: b, ms: 60), cursor: c, mistakes: [], attempts: [], status: [c: .pending], committedCursor: c)
        t.on(.asr(tentative: [stopped, next]), cursor: c, mistakes: [], attempts: [], status: [c: .mistakeLive, c + 1: .hidden], committedCursor: c)
        t.on(.asr(final: [stopped], tentative: [next]), cursor: c, mistakes: [c], attempts: [attempt(c, stopped)],
             status: [c: .mistakeCommitted, c + 1: .hidden], committedCursor: c)
    }

    func testMinSilenceBoundary() {
        let start = 1000
        do {
            let (t, c) = atRahim()
            let b = t.block
            t.on(.asr(tentative: [word(rahimStop, b)]), cursor: c, mistakes: [], attempts: [], status: [c: .pending], committedCursor: c)
            let at = b * blockSamples + start
            t.on(.silence(at, at + 1599), cursor: c, mistakes: [], attempts: [], status: [c: .pending], committedCursor: c)
        }
        do {
            let (t, c) = atRahim()
            let b = t.block
            t.on(.asr(tentative: [word(rahimStop, b)]), cursor: c, mistakes: [], attempts: [], status: [c: .pending], committedCursor: c)
            let at = b * blockSamples + start
            t.on(.silence(at, at + 1600), cursor: c + 1, mistakes: [], attempts: [], status: [c: .correct], committedCursor: c)
        }
    }

    func testNextWordDecodedBeforeTheSilenceMeansNoStopForTheEarlierWord() {
        let (t, c) = atRahim()
        let b = t.block
        let stopped = word(rahimStop, b), next = r(c + 1, b + 1)
        t.on(.asr(tentative: [stopped, next]), cursor: c, mistakes: [], attempts: [], status: [c: .mistakeLive, c + 1: .hidden], committedCursor: c)
        t.on(silence(after: b + 1, ms: 300), cursor: c, mistakes: [], attempts: [], status: [c: .mistakeLive, c + 1: .hidden], committedCursor: c)
    }

    /// A silence that ended before the word was decoded says nothing about the word's ending.
    func testSilenceBeforeTheWordIsNoEvidence() {
        let (t, c) = atRahim()
        let b = t.block
        let stopped = word(rahimStop, b + 2)
        t.on(silence(after: b, ms: 300), cursor: c, mistakes: [], attempts: [], status: [c: .hidden], committedCursor: c)
        t.on(.asr(tentative: [stopped]), cursor: c, mistakes: [], attempts: [], status: [c: .pending], committedCursor: c)
        t.on(.asr(tentative: [stopped, r(c + 1, b + 3)]), cursor: c, mistakes: [], attempts: [], status: [c: .mistakeLive, c + 1: .hidden], committedCursor: c)
    }

    func testPendingThenNextWordWithoutSilenceIsRed() {
        let (t, c) = atRahim()
        let b = t.block
        let stopped = word(rahimStop, b)
        t.on(.asr(tentative: [stopped]), cursor: c, mistakes: [], attempts: [], status: [c: .pending], committedCursor: c)
        t.on(.asr(tentative: [stopped, r(c + 1, b + 1)]), cursor: c, mistakes: [], attempts: [], status: [c: .mistakeLive, c + 1: .hidden], committedCursor: c)
    }

    /// The revised word is decoded after the silence, so `isStop` no longer holds. Only the label by flat index keeps it.
    func testStopLabelSurvivesRevision() {
        let (t, c) = atRahim()
        let b = t.block
        t.on(.asr(tentative: [word(rahimStop, b)]), cursor: c, mistakes: [], attempts: [], status: [c: .pending], committedCursor: c)
        t.on(silence(after: b, ms: 300), cursor: c + 1, mistakes: [], attempts: [], status: [c: .correct], committedCursor: c)
        let revised = word("الرَّحِيمْ", b + 3)
        t.on(.asr(tentative: [revised, r(c + 1, b + 4)]), cursor: c + 2, mistakes: [], attempts: [], status: [c: .correct, c + 1: .correct], committedCursor: c)
        t.on(.asr(final: [revised], tentative: [r(c + 1, b + 4)]), cursor: c + 2, mistakes: [], attempts: [], status: [c: .correct, c + 1: .correct], committedCursor: c + 1)
    }

    func testStopLabelDoesNotLeakToTheNextWord() {
        let (t, c) = atRahim()
        let b = t.block
        let stopped = word(rahimStop, b)
        t.on(.asr(tentative: [stopped]), cursor: c, mistakes: [], attempts: [], status: [c: .pending], committedCursor: c)
        t.on(silence(after: b, ms: 300), cursor: c + 1, mistakes: [], attempts: [], status: [c: .correct], committedCursor: c)
        t.on(.asr(tentative: [stopped, word("مَالِكْ", b + 2), r(c + 2, b + 3)]), cursor: c + 1, mistakes: [], attempts: [],
             status: [c: .correct, c + 1: .mistakeLive, c + 2: .hidden], committedCursor: c)
    }

    /// Open silence measures up to now, then closes under the same start. A duplicate instead of an upsert would leave
    /// it open for ever and credit the next word with a stop.
    func testOpenSilenceUsesNowAndIsUpsertedWhenItCloses() {
        let (t, c) = atRahim()
        let b = t.block
        let end = b * blockSamples
        let stopped = word(rahimStop, b)
        let start = end + 800
        t.on(.asr(tentative: [stopped]), cursor: c, mistakes: [], attempts: [], status: [c: .pending], committedCursor: c)
        t.on(.clock(start + 1600), cursor: c, mistakes: [], attempts: [], status: [c: .pending], committedCursor: c)
        t.on(.silence(start, nil), cursor: c + 1, mistakes: [], attempts: [], status: [c: .correct], committedCursor: c)
        t.on(.silence(start, start + 4800), cursor: c + 1, mistakes: [], attempts: [], status: [c: .correct], committedCursor: c)

        let wrongEnding = word("مَالِكْ", b + 2)
        t.on(.asr(tentative: [stopped, wrongEnding]), cursor: c + 1, mistakes: [], attempts: [], status: [c: .correct, c + 1: .pending], committedCursor: c)
        t.on(.clock(wrongEnding.start + 1000), cursor: c + 1, mistakes: [], attempts: [], status: [c: .correct, c + 1: .pending], committedCursor: c)
    }

    // MARK: - Wrong ending connected, pending

    func testWrongEndingLastInTailIsPendingNotRed() {
        let (t, c) = atKhalaqa()
        let b = t.block
        t.on(.asr(tentative: [word("خَلَقُ", b)]), cursor: c, mistakes: [], attempts: [], status: [c: .pending, c + 1: .hidden], committedCursor: c)
        t.on(.asr(tentative: [word("خَلَقُ", b)]), cursor: c, mistakes: [], attempts: [], status: [c: .pending, c + 1: .hidden], committedCursor: c)
    }

    func testWrongEndingWithNextWordPresentIsRedInstantly() {
        let (t, c) = atKhalaqa()
        let b = t.block
        t.on(.asr(tentative: [word("خَلَقُ", b), r(c + 1, b + 1)]), cursor: c, mistakes: [], attempts: [], status: [c: .mistakeLive, c + 1: .hidden], committedCursor: c)
    }

    func testWrongEndingFinalWithNextWordIsCommittedRedInstantly() {
        let (t, c) = atKhalaqa()
        let b = t.block
        let wrong = word("خَلَقُ", b), next = r(c + 1, b + 1)
        t.on(.asr(final: [wrong], tentative: [next]), cursor: c, mistakes: [c], attempts: [attempt(c, wrong)],
             status: [c: .mistakeCommitted, c + 1: .hidden], committedCursor: c, endSample: wrong.end)
    }

    func testWrongEndingFinalPastTheDeadlineIsCommittedRedInstantly() {
        let (t, c) = atKhalaqa()
        let b = t.block
        let wrong = word("خَلَقُ", b)
        t.on(.clock(wrong.end + stopDeadlineSamples + 1), cursor: c, mistakes: [], attempts: [], status: [c: .hidden], committedCursor: c)
        t.on(.asr(final: [wrong]), cursor: c, mistakes: [c], attempts: [attempt(c, wrong)], status: [c: .mistakeCommitted], committedCursor: c)
    }

    func testWrongLettersLastInTailAreRedNotPending() {
        let (t, c) = atKhalaqa()
        t.on(.asr(tentative: [word(junk, t.block)]), cursor: c, mistakes: [], attempts: [], status: [c: .mistakeLive], committedCursor: c)
    }

    func testPendingPastTheDeadlineTurnsRedLiveOnly() {
        let (t, c) = atKhalaqa()
        let b = t.block
        let wrong = word("خَلَقُ", b)
        t.on(.asr(tentative: [wrong]), cursor: c, mistakes: [], attempts: [], status: [c: .pending], committedCursor: c)
        t.on(.clock(wrong.end + 2000), cursor: c, mistakes: [], attempts: [], status: [c: .pending], committedCursor: c)
        t.on(.clock(wrong.end + 8000), cursor: c, mistakes: [], attempts: [], status: [c: .mistakeLive, c + 1: .hidden], committedCursor: c)
    }

    // MARK: - Handover

    func testHandover_PromotesWordsEndingBeforeTheNewWindow() {
        let (t, c) = atKhalaqa()
        // Block 50 is exactly 15 s: a word ending there doesn't end before the window.
        t.on(.asr(tentative: [r(c, 47), r(c + 1, 48), r(c + 2, 49, to: 50)]), cursor: c + 3, mistakes: [], attempts: [],
             status: [c: .correct, c + 2: .correct], committedCursor: c)
        t.on(.asr(tentative: [r(c + 2, 49, to: 50), r(c + 3, 51)], window: window15s), cursor: c + 4, mistakes: [], attempts: [],
             status: [c: .correct, c + 1: .correct, c + 2: .correct, c + 3: .correct], committedCursor: c + 2, endSample: 48 * blockSamples)
        t.on(.asr(final: [r(c + 2, 49, to: 50), r(c + 3, 51)], tentative: [r(c + 4, 82), r(c + 5, 83), r(c + 6, 84)]), cursor: c + 7, mistakes: [], attempts: [],
             status: [c + 3: .correct, c + 6: .correct], committedCursor: c + 4, endSample: 51 * blockSamples)
        // 25 s falls inside block 83..84.
        t.on(.asr(tentative: [r(c + 6, 84), r(c + 7, 85)], window: window25s), cursor: c + 8, mistakes: [], attempts: [],
             status: [c + 5: .correct, c + 7: .correct], committedCursor: c + 6, endSample: 83 * blockSamples)
        t.assertDeterministic()
    }

    func testHandover_OverlapWordsResentAreSteppedOnce() {
        let (t, c) = atKhalaqa()
        t.on(.asr(tentative: [r(c, 47), r(c + 1, 48)]), cursor: c + 2, mistakes: [], attempts: [], status: [c: .correct, c + 1: .correct], committedCursor: c)
        t.on(.asr(final: [r(c, 47), r(c + 1, 48)], tentative: [r(c + 2, 50)], window: window15s), cursor: c + 3, mistakes: [], attempts: [],
             status: [c + 1: .correct, c + 2: .correct], committedCursor: c + 2, endSample: 48 * blockSamples)
        t.on(.asr(final: [r(c + 2, 50)], tentative: [r(c + 3, 51)]), cursor: c + 4, mistakes: [], attempts: [],
             status: [c + 2: .correct, c + 3: .correct], committedCursor: c + 3, endSample: 50 * blockSamples)
        // Had the resent words been counted, this ordinal would be off and sticky wouldn't cover the revision.
        t.on(.asr(tentative: [word(junk, 51)]), cursor: c + 4, mistakes: [], attempts: [], status: [c + 3: .correct, c + 4: .hidden], committedCursor: c + 3)
    }

    func testHandover_WrongWordInPromotionAndFinalIsCountedOnce() {
        let (t, c) = atKhalaqa()
        let wrong = word(junk, 47)
        t.on(.asr(tentative: [wrong]), cursor: c, mistakes: [], attempts: [], status: [c: .mistakeLive], committedCursor: c)
        t.on(.asr(final: [wrong], tentative: [r(c, 50)], window: window15s), cursor: c + 1, mistakes: [c], attempts: [attempt(c, wrong)],
             status: [c: .correctAfterMistake], committedCursor: c, endSample: wrong.end)
        t.on(.asr(final: [r(c, 50)], tentative: [r(c + 1, 51)]), cursor: c + 2, mistakes: [c], attempts: [],
             status: [c: .correctAfterMistake, c + 1: .correct], committedCursor: c + 1)
    }

    func testHandover_RedecodedOverlapIsNotRejudged() {
        let (t, c) = atKhalaqa()
        t.on(.asr(tentative: [r(c, 47), r(c + 1, 48)]), cursor: c + 2, mistakes: [], attempts: [], status: [c: .correct, c + 1: .correct], committedCursor: c)
        t.on(.asr(tentative: [word(junk, 47), r(c + 2, 50)], window: window15s), cursor: c + 3, mistakes: [], attempts: [],
             status: [c: .correct, c + 1: .correct, c + 2: .correct], committedCursor: c + 2)
        t.on(.asr(final: [word(junk2, 47), r(c + 2, 50)], tentative: [r(c + 3, 51)]), cursor: c + 4, mistakes: [], attempts: [],
             status: [c + 2: .correct, c + 3: .correct], committedCursor: c + 3)
    }

    /// The fragment of a wrong word would be a second wrong attempt if it weren't dropped; of a right word it's silent
    /// either way, so the wrong case is what checks this.
    func testHandover_FragmentAtTheJoinIsDropped() {
        let (t, c) = atKhalaqa()
        let wrong = word(junk, 47, to: 48)
        t.on(.asr(tentative: [wrong]), cursor: c, mistakes: [], attempts: [], status: [c: .mistakeLive], committedCursor: c)
        t.on(.asr(final: [word("نَصَ", 48)], tentative: [r(c, 50)], window: window15s), cursor: c + 1, mistakes: [c], attempts: [attempt(c, wrong)],
             status: [c: .correctAfterMistake], committedCursor: c, endSample: wrong.end)
        t.on(.asr(final: [r(c, 50)], tentative: [r(c + 1, 51)]), cursor: c + 2, mistakes: [c], attempts: [],
             status: [c: .correctAfterMistake, c + 1: .correct], committedCursor: c + 1)
    }

    func testHandover_FragmentOfACorrectWordAtTheJoin() {
        let (t, c) = atKhalaqa()
        t.on(.asr(tentative: [r(c, 47, to: 48)]), cursor: c + 1, mistakes: [], attempts: [], status: [c: .correct], committedCursor: c)
        t.on(.asr(tentative: [word("خَلَ", 48), r(c + 1, 50)], window: window15s), cursor: c + 2, mistakes: [], attempts: [],
             status: [c: .correct, c + 1: .correct], committedCursor: c + 1, endSample: 48 * blockSamples)
    }

    func testHandover_PromotedWordKeepsItsStopEvidence() {
        let (t, c) = atRahim()
        let stopped = word(rahimStop, 47), next = r(c + 1, 50)
        t.on(.asr(tentative: [stopped, next]), cursor: c, mistakes: [], attempts: [], status: [c: .mistakeLive], committedCursor: c)
        t.on(silence(after: 47, ms: 300), cursor: c + 2, mistakes: [], attempts: [], status: [c: .correct, c + 1: .correct], committedCursor: c)
        t.on(.asr(tentative: [next], window: window15s), cursor: c + 2, mistakes: [], attempts: [],
             status: [c: .correct, c + 1: .correct], committedCursor: c + 1, endSample: stopped.end)
    }

    func testHandover_PromotedWrongEndingWithoutSilenceIsAMistake() {
        let (t, c) = atRahim()
        let stopped = word(rahimStop, 47), next = r(c + 1, 50)
        t.on(.asr(tentative: [stopped, next]), cursor: c, mistakes: [], attempts: [], status: [c: .mistakeLive], committedCursor: c)
        t.on(.asr(tentative: [next], window: window15s), cursor: c, mistakes: [c], attempts: [attempt(c, stopped)],
             status: [c: .mistakeCommitted, c + 1: .hidden], committedCursor: c, endSample: stopped.end)
    }

    func testDedupeTolerance() {
        let (t, c) = atKhalaqa()
        let b = t.block
        let first = r(c, b, to: b + 2)
        let endSample = first.end
        t.on(.asr(final: [first], tentative: [word("السَّ", b + 3)]), cursor: c + 1, mistakes: [], attempts: [],
             status: [c: .correct, c + 1: .hidden], committedCursor: c + 1, endSample: endSample)
        var next = r(c + 1, b + 3)
        next.start = endSample - 3000
        t.on(.asr(tentative: [next]), cursor: c + 1, mistakes: [], attempts: [], status: [c + 1: .hidden], committedCursor: c + 1)
        next.start = endSample - 1000
        t.on(.asr(tentative: [next]), cursor: c + 2, mistakes: [], attempts: [], status: [c + 1: .correct], committedCursor: c + 1)
    }

    // MARK: - Backtrack

    func testBacktrack_ToTheBound() {
        let (t, f, c) = in32_4()
        let b = t.block
        let before = Set(f..<c)
        let run = (0..<10).map { r(f + $0, b + $0) }
        for count in 1...10 {
            t.on(.asr(tentative: Array(run.prefix(count))), cursor: c, mistakes: [], attempts: [],
                 status: [f: .correct, c - 1: .correct, c: .hidden], committedCursor: c, revealed: before)
        }
        let then = r(c, b + 10)
        t.on(.asr(tentative: run + [then]), cursor: c + 1, mistakes: [], attempts: [], status: [c: .correct, c + 1: .hidden], committedCursor: c)
        t.on(.asr(final: run, tentative: [then]), cursor: c + 1, mistakes: [], attempts: [], status: [c: .correct, f: .correct], committedCursor: c)
        t.on(.asr(final: [then], tentative: [r(c + 1, b + 11)]), cursor: c + 2, mistakes: [], attempts: [],
             status: [c: .correct, c + 1: .correct], committedCursor: c + 1)
    }

    func testBacktrack_PartialRepeatThenExpected() {
        let (t, f, c) = in32_4()
        let b = t.block
        t.on(.asr(tentative: [r(f, b), r(f + 1, b + 1)]), cursor: c, mistakes: [], attempts: [], status: [c: .hidden], committedCursor: c)
        t.on(.asr(tentative: [r(f, b), r(f + 1, b + 1), r(c, b + 2)]), cursor: c + 1, mistakes: [], attempts: [], status: [c: .correct], committedCursor: c)
    }

    /// Repeats go by letters only: no harm in a slip on a word already revealed.
    func testBacktrack_WrongVowelInARepeatIsHarmless() {
        let (t, f, c) = in32_4()
        let b = t.block
        t.on(.asr(final: [word("اللَّهَ", b)], tentative: [r(f + 1, b + 1)]), cursor: c, mistakes: [], attempts: [],
             status: [f: .correct, c: .hidden], committedCursor: c)
    }

    func testBacktrack_IntoThePreviousAyahIsRedOnTheCursor() {
        let (t, f, c) = in32_4()
        let b = t.block
        let runUp = [r(f - 2, b), r(f - 1, b + 1)]
        XCTAssertEqual(Q.text(f - 1), "يَهْتَدُونَ")
        t.on(.asr(tentative: [runUp[1]]), cursor: c, mistakes: [], attempts: [], status: [c: .mistakeLive, f - 1: .shown], committedCursor: c)
        t.on(.asr(tentative: runUp), cursor: c, mistakes: [], attempts: [], status: [c: .mistakeLive, f - 2: .shown, f - 1: .shown], committedCursor: c)
        t.on(.asr(final: runUp, tentative: [r(f, b + 2)]), cursor: c, mistakes: [c], attempts: runUp.map { attempt(c, $0) },
             status: [c: .mistakeCommitted, f - 1: .shown], committedCursor: c)
        t.on(.asr(final: [r(f, b + 2)], tentative: [r(c, b + 3)]), cursor: c + 1, mistakes: [c], attempts: [],
             status: [c: .correctAfterMistake, f: .correct], committedCursor: c)
    }

    func testBacktrack_RepeatRunStaysAliveAcrossPromotion() {
        let (t, f, c) = in32_4()
        let b = t.block
        for index in 0..<4 {
            t.on(.asr(final: [r(f + index, b + index)], tentative: [r(f + index + 1, b + index + 1)]), cursor: c, mistakes: [], attempts: [],
                 status: [c: .hidden], committedCursor: c, revealed: Set(f..<c))
        }
    }

    private var twin: (first: Int, second: Int) { (Q.flat(55, 13), Q.flat(55, 16)) }

    func testTwin55_13_RepeatedFromTheNextAyah() {
        let c = Q.flat(55, 14)
        let t = session(lockAt: Q.flat(55, 12), cursorAt: c)
        let b = t.block
        let run = (0..<4).map { r(twin.first + $0, b + $0) }
        for count in 1...4 {
            t.on(.asr(tentative: Array(run.prefix(count))), cursor: c, mistakes: [], attempts: [], status: [c: .hidden, twin.first: .correct], committedCursor: c)
        }
        t.on(.asr(tentative: run + [r(c, b + 4)]), cursor: c + 1, mistakes: [], attempts: [], status: [c: .correct], committedCursor: c)
    }

    /// The same words are the expected ones here: expected first, so each reveals.
    func testTwin55_13_ExpectedWordWinsOverRepeat() {
        let c = twin.second
        let t = session(lockAt: Q.flat(55, 12), cursorAt: c)
        let b = t.block
        var tail: [ASRWord] = []
        for index in 0..<4 {
            tail.append(word(Q.text(twin.first + index), b + index))
            t.on(.asr(tentative: tail), cursor: c + index + 1, mistakes: [], attempts: [], status: [c + index: .correct], committedCursor: c)
        }
    }

    func testTwin55_13_RepeatLatestThenContinues() {
        let c = Q.flat(55, 17)
        let t = session(lockAt: Q.flat(55, 12), cursorAt: c)
        let b = t.block
        let run = (0..<4).map { r(twin.second + $0, b + $0) }
        t.on(.asr(tentative: run), cursor: c, mistakes: [], attempts: [], status: [c: .hidden], committedCursor: c)
        t.on(.asr(final: run, tentative: [r(c, b + 4)]), cursor: c + 1, mistakes: [], attempts: [], status: [c: .correct], committedCursor: c)
    }

    /// Only the earlier twin is followed by خلق, so the longest run picks it; "latest" alone would go red here.
    func testTwin55_13_LongestRunPicksTheOccurrence() {
        let c = Q.flat(55, 17)
        let t = session(lockAt: Q.flat(55, 12), cursorAt: c)
        let b = t.block
        let run = (0..<6).map { r(twin.first + $0, b + $0) }
        t.on(.asr(tentative: run), cursor: c, mistakes: [], attempts: [], status: [c: .hidden], committedCursor: c)
        t.on(.asr(final: run, tentative: [r(twin.first + 6, b + 6)]), cursor: c, mistakes: [], attempts: [], status: [c: .hidden], committedCursor: c)
    }

    func testTwinFatiha_RepeatInsideTheBound() {
        let c = Q.flat(1, 5)
        let start = Q.flat(1, 3)
        let t = session(lockAt: start, cursorAt: c)
        let b = t.block
        t.on(.asr(tentative: [r(start, b), r(start + 1, b + 1)]), cursor: c, mistakes: [], attempts: [],
             status: [start: .correct, start + 1: .correct, c: .hidden, Q.flat(1, 1, 3): .shown], committedCursor: c, revealed: Set(start..<c))
        let run = (0..<(c - start)).map { r(start + $0, b + $0) }
        t.on(.asr(tentative: run + [r(c, b + run.count)]), cursor: c + 1, mistakes: [], attempts: [], status: [c: .correct, c + 1: .hidden], committedCursor: c)
    }

    /// 1:1 is before the bound: its first two words aren't a repeat, unlike the twin words that follow them.
    func testTwinFatiha_WordsBeforeTheBoundAreRed() {
        let c = Q.flat(1, 5)
        let t = session(lockAt: Q.flat(1, 3), cursorAt: c)
        let b = t.block
        let bism = r(Q.flat(1, 1), b)
        t.on(.asr(tentative: [bism]), cursor: c, mistakes: [], attempts: [], status: [c: .mistakeLive, Q.flat(1, 1): .shown], committedCursor: c)
        t.on(.asr(final: [bism], tentative: [r(Q.flat(1, 1) + 1, b + 1)]), cursor: c, mistakes: [c], attempts: [attempt(c, bism)],
             status: [c: .mistakeCommitted, Q.flat(1, 1): .shown], committedCursor: c)
    }

    // MARK: - Skip, merge, split

    func testSkip_RedOnTheExpectedNextStaysHidden() {
        let (t, c) = atKhalaqa()
        let b = t.block
        let skipped = r(c + 1, b)
        t.on(.asr(tentative: [skipped]), cursor: c, mistakes: [], attempts: [], status: [c: .mistakeLive, c + 1: .hidden], committedCursor: c)
        t.on(.asr(final: [skipped], tentative: [r(c + 2, b + 1)]), cursor: c, mistakes: [c], attempts: [attempt(c, skipped)],
             status: [c: .mistakeCommitted, c + 1: .hidden, c + 2: .hidden], committedCursor: c)
    }

    func testSkip_ThenGoingBackRevealsInOrder() {
        let (t, c) = atKhalaqa()
        let b = t.block
        let skipped = r(c + 1, b)
        t.on(.asr(final: [skipped], tentative: [r(c, b + 1)]), cursor: c + 1, mistakes: [c], attempts: [attempt(c, skipped)],
             status: [c: .correctAfterMistake, c + 1: .hidden], committedCursor: c)
        t.on(.asr(final: [r(c, b + 1)], tentative: [r(c + 1, b + 2)]), cursor: c + 2, mistakes: [c], attempts: [],
             status: [c: .correctAfterMistake, c + 1: .correct], committedCursor: c + 1)
    }

    func testMerge_RevealsBoth() {
        let (t, c) = atKhalaqa()
        let b = t.block
        let merged = word(Q.text(c) + Q.text(c + 1), b)
        t.on(.asr(tentative: [merged]), cursor: c + 2, mistakes: [], attempts: [], status: [c: .correct, c + 1: .correct, c + 2: .hidden], committedCursor: c)
        t.on(.asr(final: [merged], tentative: [r(c + 2, b + 1)]), cursor: c + 3, mistakes: [], attempts: [],
             status: [c: .correct, c + 1: .correct, c + 2: .correct], committedCursor: c + 2, endSample: merged.end)
        // One ordinal for the merged word: the word after it is still covered by sticky.
        t.on(.asr(tentative: [word(junk, b + 1)]), cursor: c + 3, mistakes: [], attempts: [], status: [c + 2: .correct], committedCursor: c + 2)
    }

    func testMerge_WrongFirstPartIsRedOnTheFirst() {
        let (t, c) = atKhalaqa()
        let merged = word("خَلَقُ" + Q.text(c + 1), t.block)
        t.on(.asr(tentative: [merged]), cursor: c, mistakes: [], attempts: [], status: [c: .mistakeLive, c + 1: .hidden], committedCursor: c)
    }

    /// "Red on the first wrong part", and red is always on the cursor: so the first part is revealed.
    func testMerge_WrongSecondPartIsRedOnTheSecond() {
        let (t, c) = atKhalaqa()
        let merged = word(Q.text(c) + "الصَّمَاوَاتِ", t.block)
        t.on(.asr(tentative: [merged]), cursor: c + 1, mistakes: [], attempts: [], status: [c: .correct, c + 1: .mistakeLive], committedCursor: c)
    }

    func testSplit_RevealsOneAndConsumesTwo() {
        let c = Q.flat(32, 4, 5)
        XCTAssertEqual(Q.text(c), "وَالْأَرْضَ")
        let t = session(lockAt: Q.flat(32, 3), cursorAt: c)
        let b = t.block
        let head = word("وَالْ", b), rest = word("أَرْضَ", b + 1)
        t.on(.asr(tentative: [head]), cursor: c, mistakes: [], attempts: [], status: [c: .hidden], committedCursor: c)
        t.on(.asr(tentative: [head, rest]), cursor: c + 1, mistakes: [], attempts: [], status: [c: .correct, c + 1: .hidden], committedCursor: c)
        t.on(.asr(tentative: [head, rest, r(c + 1, b + 2)]), cursor: c + 2, mistakes: [], attempts: [], status: [c: .correct, c + 1: .correct], committedCursor: c)
        t.on(.asr(final: [head, rest], tentative: [r(c + 1, b + 2)]), cursor: c + 2, mistakes: [], attempts: [],
             status: [c: .correct, c + 1: .correct], committedCursor: c + 1, endSample: rest.end)
        // The ordinal counted both parts, so this revision still lands on the sticky word.
        t.on(.asr(tentative: [word(junk, b + 2)]), cursor: c + 2, mistakes: [], attempts: [], status: [c + 1: .correct], committedCursor: c + 1)
    }

    /// Promoting one part at a time must not judge the second part as a word of its own.
    func testSplit_AcrossPromotionMakesNoMistake() {
        let c = Q.flat(32, 4, 5)
        let t = session(lockAt: Q.flat(32, 3), cursorAt: c)
        let b = t.block
        let head = word("وَالْ", b), rest = word("أَرْضَ", b + 1)
        t.on(.asr(final: [head], tentative: [rest]), cursor: c + 1, mistakes: [], attempts: [], status: [c: .correct, c + 1: .hidden])
        t.on(.asr(final: [rest], tentative: [r(c + 1, b + 2)]), cursor: c + 2, mistakes: [], attempts: [],
             status: [c: .correct, c + 1: .correct], committedCursor: c + 1, endSample: rest.end)
    }

    func testSplit_WrongSecondPartIsRed() {
        let c = Q.flat(32, 4, 5)
        let t = session(lockAt: Q.flat(32, 3), cursorAt: c)
        let b = t.block
        t.on(.asr(tentative: [word("وَالْ", b), word("أَرْضُ", b + 1), r(c + 1, b + 2)]), cursor: c, mistakes: [], attempts: [],
             status: [c: .mistakeLive, c + 1: .hidden], committedCursor: c)
    }

    // MARK: - Preamble

    private func atSurah113() -> (TrackerScript, Int) {
        let c = Q.flat(113, 1)
        return (session(lockAt: Q.flat(112, 1), cursorAt: c), c)
    }

    func testBasmalaAtSurahStartIsSkipped() {
        let (t, c) = atSurah113()
        let b = t.block
        let basmala = (0..<4).map { r(Q.flat(1, 1) + $0, b + $0) }
        t.on(.asr(tentative: basmala), cursor: c, mistakes: [], attempts: [], status: [c: .hidden], committedCursor: c)
        t.on(.asr(final: basmala, tentative: [r(c, b + 4)]), cursor: c + 1, mistakes: [], attempts: [], status: [c: .correct], committedCursor: c)
    }

    func testIstiadhaIsSkipped() {
        let (t, c) = atSurah113()
        let b = t.block
        let istiadha = ["أَعُوذُ", "بِاللَّهِ", "مِنَ", "الشَّيْطَانِ", "الرَّجِيمِ"].enumerated().map { word($1, b + $0) }
        t.on(.asr(tentative: istiadha), cursor: c, mistakes: [], attempts: [], status: [c: .hidden], committedCursor: c)
        t.on(.asr(final: istiadha, tentative: [r(c, b + 5)]), cursor: c + 1, mistakes: [], attempts: [], status: [c: .correct], committedCursor: c)
    }

    // MARK: - Mistake stats

    func testMistakeCountedOnceEveryAttemptLogged() {
        let (t, c) = atKhalaqa()
        let b = t.block
        let first = word(junk, b), second = word(junk2, b + 1, to: b + 2), third = word("خَلَصَ", b + 3)
        t.on(.asr(final: [first], tentative: [second]), cursor: c, mistakes: [c], attempts: [attempt(c, first)], status: [c: .mistakeCommitted], committedCursor: c, endSample: first.end)
        t.on(.asr(final: [second], tentative: [third]), cursor: c, mistakes: [c], attempts: [attempt(c, second)], status: [c: .mistakeCommitted], committedCursor: c, endSample: second.end)
        t.on(.asr(final: [third], tentative: [r(c, b + 4)]), cursor: c + 1, mistakes: [c], attempts: [attempt(c, third)], status: [c: .correctAfterMistake], committedCursor: c, endSample: third.end)
        XCTAssertEqual(t.snap.mistakeCount, 1)
    }

    func testRedTextStaysAfterTheCursorMovesOn() {
        let (t, c) = atKhalaqa()
        let b = t.block
        let wrong = word(junk, b)
        t.on(.asr(final: [wrong], tentative: [r(c, b + 1)]), cursor: c + 1, mistakes: [c], attempts: [attempt(c, wrong)], status: [c: .correctAfterMistake], committedCursor: c)
        t.on(.asr(final: [r(c, b + 1)], tentative: [r(c + 1, b + 2)]), cursor: c + 2, mistakes: [c], attempts: [],
             status: [c: .correctAfterMistake, c + 1: .correct], committedCursor: c + 1)
        t.on(.asr(final: [r(c + 1, b + 2)], tentative: [r(c + 2, b + 3)]), cursor: c + 3, mistakes: [c], attempts: [],
             status: [c: .correctAfterMistake, c + 1: .correct, c + 2: .correct], committedCursor: c + 2)
        XCTAssertTrue(t.snap.committed.revealed.contains(c))
    }

    func testMistakesOnDifferentWordsCountSeparately() {
        let (t, c) = atKhalaqa()
        let b = t.block
        let wrong1 = word(junk, b), wrong2 = word(junk2, b + 2)
        t.on(.asr(final: [wrong1, r(c, b + 1), wrong2], tentative: [r(c + 1, b + 3)]), cursor: c + 2, mistakes: [c, c + 1],
             attempts: [attempt(c, wrong1), attempt(c + 1, wrong2)], status: [c: .correctAfterMistake, c + 1: .correctAfterMistake], committedCursor: c + 1)
        XCTAssertEqual(t.snap.mistakeCount, 2)
    }

    // MARK: - Promotion

    /// No promotion after N updates or T ms: those were cut on purpose.
    func testTentativeIsNeverPromoted() {
        let (t, c) = atKhalaqa()
        let b = t.block
        let endBefore = t.snap.committed.endSample
        let tail = [r(c, b)]
        for _ in 0..<5 {
            t.on(.asr(tentative: tail), cursor: c + 1, mistakes: [], attempts: [], status: [c: .correct], committedCursor: c, endSample: endBefore)
        }
        t.on(.clock((b + 100) * blockSamples), cursor: c + 1, mistakes: [], attempts: [], status: [c: .correct], committedCursor: c, endSample: endBefore)
        t.on(.asr(tentative: tail), cursor: c + 1, mistakes: [], attempts: [], status: [c: .correct], committedCursor: c, endSample: endBefore)
        t.on(silence(after: b, ms: 300), cursor: c + 1, mistakes: [], attempts: [], status: [c: .correct], committedCursor: c, endSample: endBefore)
        t.on(.asr(tentative: tail), cursor: c + 1, mistakes: [], attempts: [], status: [c: .correct], committedCursor: c, endSample: endBefore)
    }

    func testTentativeWrongWordIsNeverPromotedByTime() {
        let (t, c) = atKhalaqa()
        let b = t.block
        t.on(.asr(tentative: [word(junk, b)]), cursor: c, mistakes: [], attempts: [], status: [c: .mistakeLive], committedCursor: c)
        t.on(.clock((b + 100) * blockSamples), cursor: c, mistakes: [], attempts: [], status: [c: .mistakeLive], committedCursor: c)
        t.on(.asr(tentative: [word(junk, b)]), cursor: c, mistakes: [], attempts: [], status: [c: .mistakeLive], committedCursor: c)
    }

    func testFinalWordWithANextWordIsPromoted() {
        let (t, c) = atKhalaqa()
        let b = t.block
        t.on(.asr(final: [r(c, b, to: b + 1)], tentative: [r(c + 1, b + 2)]), cursor: c + 2, mistakes: [], attempts: [],
             status: [c: .correct, c + 1: .correct], committedCursor: c + 1, endSample: (b + 1) * blockSamples)
        XCTAssertTrue(t.snap.committed.revealed.contains(c))
    }

    func testFinalWordWithUndecidedStopIsHeldBack() {
        let (t, c) = atKhalaqa()
        let b = t.block
        let endBefore = t.snap.committed.endSample
        let only = r(c, b)
        t.on(.asr(final: [only]), cursor: c + 1, mistakes: [], attempts: [], status: [c: .correct], committedCursor: c, endSample: endBefore)
        t.on(.clock(only.end + stopDeadlineSamples), cursor: c + 1, mistakes: [], attempts: [], status: [c: .correct], committedCursor: c, endSample: endBefore)
        t.on(.asr(), cursor: c + 1, mistakes: [], attempts: [], status: [c: .correct], committedCursor: c, endSample: endBefore)
    }

    func testFinalsArePromotedAsAPrefix() {
        let (t, c) = atKhalaqa()
        let b = t.block
        t.on(.asr(final: [r(c, b), r(c + 1, b + 1)]), cursor: c + 2, mistakes: [], attempts: [], status: [c: .correct, c + 1: .correct], committedCursor: c + 1, endSample: b * blockSamples)
        t.on(.asr(tentative: [r(c + 2, b + 2)]), cursor: c + 3, mistakes: [], attempts: [], status: [c + 1: .correct, c + 2: .correct], committedCursor: c + 2, endSample: (b + 1) * blockSamples)
    }

    /// `final` is never re-sent: forgetting a held-back word loses it for good.
    func testHeldFinalIsPromotedByTheNextWordWithoutBeingResent() {
        let (t, c) = atKhalaqa()
        let b = t.block
        t.on(.asr(final: [r(c, b)]), cursor: c + 1, mistakes: [], attempts: [], status: [c: .correct], committedCursor: c)
        t.on(.asr(tentative: [word("السَّ", b + 1)]), cursor: c + 1, mistakes: [], attempts: [], status: [c: .correct, c + 1: .hidden], committedCursor: c + 1, endSample: b * blockSamples)
        t.on(.asr(tentative: [r(c + 1, b + 1)]), cursor: c + 2, mistakes: [], attempts: [], status: [c: .correct, c + 1: .correct], committedCursor: c + 1)
    }

    func testHeldFinalIsPromotedBySilence() {
        let (t, c) = atKhalaqa()
        let b = t.block
        t.on(.asr(final: [r(c, b)]), cursor: c + 1, mistakes: [], attempts: [], status: [c: .correct], committedCursor: c)
        t.on(silence(after: b, ms: 300), cursor: c + 1, mistakes: [], attempts: [], status: [c: .correct], committedCursor: c + 1, endSample: b * blockSamples)
    }

    func testHeldFinalIsPromotedAfterTheDeadlineByTheNextUpdate() {
        let (t, c) = atKhalaqa()
        let b = t.block
        let only = r(c, b)
        t.on(.asr(final: [only]), cursor: c + 1, mistakes: [], attempts: [], status: [c: .correct], committedCursor: c)
        t.on(.clock(only.end + stopDeadlineSamples + 1), cursor: c + 1, mistakes: [], attempts: [], status: [c: .correct])
        t.on(.asr(), cursor: c + 1, mistakes: [], attempts: [], status: [c: .correct], committedCursor: c + 1, endSample: only.end)
    }

    func testHeldFinalWrongEndingThenNextWordIsOneMistake() {
        let (t, c) = atKhalaqa()
        let b = t.block
        let wrong = word("خَلَقُ", b)
        t.on(.asr(final: [wrong]), cursor: c, mistakes: [], attempts: [], status: [c: .pending], committedCursor: c)
        t.on(.asr(tentative: [r(c, b + 1)]), cursor: c + 1, mistakes: [c], attempts: [attempt(c, wrong)], status: [c: .correctAfterMistake], committedCursor: c, endSample: wrong.end)
        t.on(.asr(tentative: [r(c, b + 1), r(c + 1, b + 2)]), cursor: c + 2, mistakes: [c], attempts: [], status: [c: .correctAfterMistake, c + 1: .correct], committedCursor: c)
    }

    /// A stop drops the final vowel, but another vowel clearly said is still wrong (وَسَبْعَ for وَسَبْعِ, 12:46).
    func testHeldFinalWrongEndingWithSilenceIsAMistake() {
        let (t, c) = atKhalaqa()
        let b = t.block
        let wrong = word("خَلَقُ", b)
        t.on(.asr(final: [wrong]), cursor: c, mistakes: [], attempts: [], status: [c: .pending], committedCursor: c)
        t.on(silence(after: b, ms: 300), cursor: c, mistakes: [c], attempts: [attempt(c, wrong)], status: [c: .mistakeCommitted], committedCursor: c)
    }

    func testHeldFinalWrongEndingPastTheDeadlineIsOneMistake() {
        let (t, c) = atKhalaqa()
        let b = t.block
        let wrong = word("خَلَقُ", b)
        t.on(.asr(final: [wrong]), cursor: c, mistakes: [], attempts: [], status: [c: .pending], committedCursor: c)
        t.apply(.clock(wrong.end + 8000))
        XCTAssertTrue([WordStatus.mistakeLive, .mistakeCommitted].contains(t.snap.status(of: c)), "\(t.snap.status(of: c))")
        t.on(.asr(), cursor: c, mistakes: [c], attempts: [attempt(c, wrong)], status: [c: .mistakeCommitted], committedCursor: c, endSample: wrong.end)
        t.on(.asr(), cursor: c, mistakes: [c], attempts: [], status: [c: .mistakeCommitted], committedCursor: c, endSample: wrong.end)
    }

    // MARK: - Noise

    private var noisy: TrackerConfig {
        var config = TrackerConfig()
        config.minWordConfidence = 0.5
        return config
    }

    func testLowConfidenceWordIsIgnored() {
        let (t, c) = atKhalaqa(config: noisy)
        let b = t.block
        let low = word(junk, b, p: 0.1)
        t.on(.asr(tentative: [low]), cursor: c, mistakes: [], attempts: [], status: [c: .hidden], committedCursor: c)
        t.on(.asr(final: [low], tentative: [r(c, b + 1)]), cursor: c + 1, mistakes: [], attempts: [], status: [c: .correct], committedCursor: c)
    }

    func testLowConfidenceCorrectWordRevealsNothing() {
        let (t, c) = atKhalaqa(config: noisy)
        t.on(.asr(tentative: [r(c, t.block, p: 0.1)]), cursor: c, mistakes: [], attempts: [], status: [c: .hidden], committedCursor: c)
    }

    func testConfidentWrongWordIsRed() {
        let (t, c) = atKhalaqa(config: noisy)
        let b = t.block
        t.on(.asr(tentative: [word(junk, b, p: 0.9)]), cursor: c, mistakes: [], attempts: [], status: [c: .mistakeLive], committedCursor: c)
        t.on(.asr(tentative: [word(junk, b, p: 0.5)]), cursor: c, mistakes: [], attempts: [], status: [c: .mistakeLive], committedCursor: c)
    }

    /// Ordinals count dropped words: filtered first, the revision of the revealed word would land on a fresh ordinal
    /// and go red, and the promotion below would record a mistake.
    func testConfidenceFlipDoesNotShiftOrdinals() {
        let (t, c) = atKhalaqa(config: noisy)
        let b = t.block
        t.on(.asr(tentative: [word(junk2, b, p: 0.9), r(c, b + 1)]), cursor: c + 1, mistakes: [], attempts: [], status: [c: .correct], committedCursor: c)
        let low = word(junk2, b, p: 0.1), revised = word(junk, b + 1)
        t.on(.asr(tentative: [low, revised, r(c + 1, b + 2)]), cursor: c + 2, mistakes: [], attempts: [], status: [c: .correct, c + 1: .correct], committedCursor: c)
        t.on(.asr(final: [low, revised], tentative: [r(c + 1, b + 2)]), cursor: c + 2, mistakes: [], attempts: [], status: [c: .correct, c + 1: .correct], committedCursor: c + 1)
    }

    // MARK: - End

    func testEnd_PendingStopEndingIsOK() {
        let (t, c) = atKhalaqa()
        let b = t.block
        let wrong = word("خَلَقْ", b)
        t.on(.asr(tentative: [wrong]), cursor: c, mistakes: [], attempts: [], status: [c: .pending], committedCursor: c)
        t.on(.end, cursor: nil, mistakes: [], attempts: [], status: [c: .correct, c + 1: .shown], committedCursor: c + 1, endSample: wrong.end, phase: .finished)
        XCTAssertTrue(t.snap.committed.revealed.contains(c))
        XCTAssertEqual(t.snap.accuracy, 1, accuracy: 1e-9)
        XCTAssertEqual(t.snap.mistakeCount, 0)
    }

    func testEnd_HeldFinalIsPromoted() {
        let (t, c) = atKhalaqa()
        let b = t.block
        let held = word("خَلَقْ", b)
        t.on(.asr(final: [held]), cursor: c, mistakes: [], attempts: [], status: [c: .pending], committedCursor: c)
        t.on(.end, cursor: nil, mistakes: [], attempts: [], status: [c: .correct, c + 1: .shown], committedCursor: c + 1, endSample: held.end, phase: .finished)
    }

    func testEnd_WrongLettersBecomeACommittedMistake() {
        let (t, c) = atKhalaqa()
        let wrong = word(junk, t.block)
        t.on(.asr(tentative: [wrong]), cursor: c, mistakes: [], attempts: [], status: [c: .mistakeLive], committedCursor: c)
        t.on(.end, cursor: nil, mistakes: [c], attempts: [attempt(c, wrong)], status: [c: .correctAfterMistake, c + 1: .shown], phase: .finished)
    }

    /// Only the last tail word counts as a stop.
    func testEnd_EarlierTailWordIsJudgedConnected() {
        let (t, c) = atKhalaqa()
        let b = t.block
        let wrong = word("خَلَقُ", b), next = r(c + 1, b + 1)
        t.on(.asr(tentative: [wrong, next]), cursor: c, mistakes: [], attempts: [], status: [c: .mistakeLive], committedCursor: c)
        t.on(.end, cursor: nil, mistakes: [c], attempts: [attempt(c, wrong), attempt(c, next)], status: [c: .correctAfterMistake, c + 1: .shown], phase: .finished)
    }

    func testEnd_EverythingVisible() {
        let bound = Q.flat(32, 3)
        let start = Q.flat(32, 3, 5)
        let t = session(lockAt: start)
        let c = start + 4
        let b = t.block
        let wrong = word(junk, b)
        t.on(.asr(final: [wrong], tentative: [r(c, b + 1)]), cursor: c + 1, mistakes: [c], attempts: [attempt(c, wrong)], status: [c: .correctAfterMistake], committedCursor: c)
        t.on(.asr(final: [r(c, b + 1)], tentative: [word(junk2, b + 2)]), cursor: c + 1, mistakes: [c], attempts: [], status: [c: .correctAfterMistake, c + 1: .mistakeLive], committedCursor: c + 1)
        let lastWrong = word(junk2, b + 2)
        t.on(.end, cursor: nil, mistakes: [c, c + 1], attempts: [attempt(c + 1, lastWrong)],
             status: [0: .shown, bound - 1: .shown, bound: .shown, start - 1: .shown, start: .correct, c: .correctAfterMistake,
                      c + 1: .correctAfterMistake, c + 2: .shown, Q.lastFlat: .shown],
             phase: .finished)
    }

    func testEnd_StatsMatchTheLog() {
        let start = Q.flat(32, 2)
        let t = session(lockAt: start)
        let c = start + 3
        let b = t.block
        XCTAssertEqual(t.snap.accuracy, 1, accuracy: 1e-9, "3 clean of 3")
        let wrong = word(junk, b)
        t.on(.asr(final: [wrong], tentative: [r(c, b + 1)]), cursor: c + 1, mistakes: [c], attempts: [attempt(c, wrong)], status: [c: .correctAfterMistake], committedCursor: c)
        XCTAssertEqual(t.snap.mistakeCount, 1)
        t.on(.asr(final: [r(c, b + 1)]), cursor: c + 1, mistakes: [c], attempts: [], status: [c: .correctAfterMistake], committedCursor: c)
        t.block = b + 2
        t.settle(mistakes: [c])
        XCTAssertEqual(t.snap.accuracy, 0.75, accuracy: 1e-9, "3 clean of 4")
        t.on(.asr(tentative: [r(c + 1, t.block)]), cursor: c + 2, mistakes: [c], attempts: [], status: [c + 1: .correct], committedCursor: c + 1)
        t.on(.end, cursor: nil, mistakes: [c], attempts: [], status: [c + 1: .correct, c + 2: .shown], committedCursor: c + 2, phase: .finished)
        XCTAssertEqual(t.snap.accuracy, 0.8, accuracy: 1e-9, "4 clean of 5")
        XCTAssertEqual(t.snap.mistakeCount, 1)
        XCTAssertEqual(t.snap.committed.attempts.count, 1)
    }

    // MARK: - Determinism

    func testSameEventsGiveTheSameSnapshots() {
        let (t, c) = atKhalaqa()
        let b = t.block
        let wrong = word(junk, b)
        t.on(.asr(tentative: [wrong]), cursor: c, mistakes: [], attempts: [], status: [c: .mistakeLive], committedCursor: c)
        t.on(.asr(final: [wrong], tentative: [r(c, b + 1)]), cursor: c + 1, mistakes: [c], attempts: [attempt(c, wrong)], status: [c: .correctAfterMistake], committedCursor: c)
        t.on(silence(after: b + 1, ms: 300), cursor: c + 1, mistakes: [c], attempts: [], status: [c: .correctAfterMistake], committedCursor: c)
        t.on(.clock((b + 4) * blockSamples), cursor: c + 1, mistakes: [c], attempts: [], status: [c: .correctAfterMistake], committedCursor: c)
        t.on(.end, cursor: nil, mistakes: [c], attempts: [], status: [c: .correctAfterMistake], committedCursor: c + 1, phase: .finished)
        t.assertDeterministic()
    }

    // MARK: - Revision invariance

    /// Same finals and same silences, with and without tail revisions. A tail word that reveals at an ordinal is
    /// followed by the same word in `final` at that ordinal, because sticky lets a tail reveal outlive a wrong final.
    func testRevisionInvariance() {
        let c = Q.flat(32, 4, 3)
        let f = Q.flat(32, 4)
        let b = 40

        struct Segment {
            var revisions: [[ASRWord]]
            var silences: [TrackerEvent] = []
            var finals: [ASRWord]
        }
        let fragment = word("خَلْ", b)
        let wrong = word(junk, b + 2)
        let stopped = word("وَالْأَرْضْ", b + 4)
        let segments = [
            Segment(revisions: [[word("خَ", b)], [fragment], [fragment, word(junk2, b + 1)], [fragment, r(c, b + 1)]],
                    finals: [fragment, r(c, b + 1)]),
            Segment(revisions: [[word("نَ", b + 2)], [word(junk2, b + 2)], [wrong, word(junk2, b + 3)], [wrong, r(c + 1, b + 3)]],
                    finals: [wrong, r(c + 1, b + 3)]),
            Segment(revisions: [[word("وَ", b + 4)], [stopped]],
                    silences: [silence(after: b + 4, ms: 300)],
                    finals: [stopped]),
            Segment(revisions: [[word(junk, b + 6)], [r(f, b + 6)], [r(f, b + 6), word(junk2, b + 7)], [r(f, b + 6), r(f + 1, b + 7)]],
                    finals: [r(f, b + 6), r(f + 1, b + 7)]),
            Segment(revisions: [[word(junk2, b + 8)]], finals: [r(c + 3, b + 8)])
        ]

        func run(revising: Bool) -> [CommittedState] {
            let t = session(lockAt: Q.flat(32, 3), cursorAt: c)
            XCTAssertLessThan(t.block, b)
            var states: [CommittedState] = []
            for segment in segments {
                if revising { segment.revisions.forEach { t.apply(.asr(tentative: $0)) } }
                segment.silences.forEach { t.apply($0) }
                t.apply(.asr(final: segment.finals))
                t.apply(.clock((segment.finals.last?.end ?? 0) + stopDeadlineSamples + 1))
                t.apply(.asr())
                states.append(t.snap.committed)
            }
            t.apply(.end)
            states.append(t.snap.committed)
            return states
        }

        let clean = run(revising: false)
        let revised = run(revising: true)
        XCTAssertEqual(clean.count, revised.count)
        for (index, (plain, withRevisions)) in zip(clean, revised).enumerated() {
            XCTAssertEqual(plain, withRevisions, "checkpoint \(index)")
        }
        XCTAssertEqual(clean[0].cursor, c + 1, "the runs did something")
        XCTAssertEqual(clean[1].mistakeWords, [c + 1])
        XCTAssertEqual(clean[1].attempts, [attempt(c + 1, wrong)])
        XCTAssertEqual(clean[2].cursor, c + 3, "the stop form passed")
        XCTAssertEqual(clean.last?.cursor, c + 4)
    }

    /// Gold: the word just recited, moving with the cursor and with a repeat; none once finished.
    func testCurrentWord() {
        let start = Q.flat(32, 2)
        var t = RecitationTracker(reference: Q.reference)
        t.asr(ASRUpdate(windowID: 0, windowStart: 0, final: (0..<3).map { word(Q.text(start + $0), 1 + $0) }, tentative: []))
        t.clock(20 * blockSamples)
        t.asr(ASRUpdate(windowID: 0, windowStart: 0, final: [], tentative: []))
        let c = start + 3
        XCTAssertEqual(t.snapshot.committed.cursor, c)
        XCTAssertEqual(t.snapshot.currentWord, c - 1)
        t.asr(ASRUpdate(windowID: 0, windowStart: 0, final: [], tentative: [word(Q.text(c), 30)]))
        XCTAssertEqual(t.snapshot.currentWord, c)

        // Repeating from the start: gold follows the repeat.
        t.asr(ASRUpdate(windowID: 0, windowStart: 0, final: [], tentative: [word(Q.text(c), 30), word(Q.text(start), 31), word(Q.text(start + 1), 32)]))
        XCTAssertEqual(t.snapshot.currentWord, start + 1)
        XCTAssertEqual(t.snapshot.cursor, c + 1)
        XCTAssertEqual(t.snapshot.status(of: start + 1), .correct, "the status itself doesn't change")

        t.end()
        XCTAssertNil(t.snapshot.currentWord, "none once finished")
    }
}
