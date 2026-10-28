import XCTest
@testable import Quran

/// One scenario per tracking rule (docs/tracker-rules.md): synthetic ASR words straight into the tracker, one
/// settled word per poll, then silence.
final class TrackerScenarioTests: XCTestCase {
    static let database = QuranDatabase()
    var db: QuranDatabase { Self.database }
    var flat: [FlatWord] { db.flatWords }

    private func at(_ surah: Int, _ ayah: Int, _ word: Int = 0) -> Int {
        db.flatStart(ofAyahIndex: db.ayahs.firstIndex { $0.surah == surah && $0.ayahNumber == ayah }!) + word
    }

    /// As-Sajdah 32:2 onwards: distinct words, all on one page.
    private var s: Int { at(32, 2) }

    private func page(_ i: Int) -> ClosedRange<Int> {
        let p = db.slot(atFlatIndex: i).page
        return p...p
    }

    private func say(_ range: Range<Int>) -> [ASRWord] { range.map { ASRWord(text: flat[$0].groundTruth) } }
    private func say(_ i: Int) -> [ASRWord] { say(i..<(i + 1)) }

    /// The word with every fatha/damma/kasra rotated: same letters, wrong harakat.
    private func wrongHarakat(_ i: Int) -> ASRWord {
        let gt = flat[i].groundTruth
        let rotated = String(String.UnicodeScalarView(gt.unicodeScalars.map { u -> Unicode.Scalar in
            switch u.value {
            case 0x064E: Unicode.Scalar(0x064F)!
            case 0x064F: Unicode.Scalar(0x0650)!
            case 0x0650: Unicode.Scalar(0x064E)!
            default: u
            }
        }))
        return ASRWord(text: rotated == gt ? gt + "\u{064B}" : rotated)
    }

    private func wrongLetter(_ i: Int) -> ASRWord { ASRWord(text: flat[i].skeleton + "ض") }

    @discardableResult
    private func run(
        _ tracker: RecitationTracker, _ words: [ASRWord], after earlier: [ASRWord] = [], pages: ClosedRange<Int>? = nil,
        silenceAtEnd: Bool = true
    ) -> [RecitationTracker.Event] {
        var settled = earlier
        var events: [RecitationTracker.Event] = []
        for word in words {
            settled.append(word)
            events += tracker.ingest(ASROutput(settled: settled, open: [], trailingSilence: false), currentPages: pages ?? page(s))
        }
        if silenceAtEnd {
            events += tracker.ingest(ASROutput(settled: settled, open: [], trailingSilence: true), currentPages: pages ?? page(s))
        }
        return events
    }

    private func tracker(strict: Bool = false) -> RecitationTracker {
        let t = RecitationTracker(database: db)
        t.strictness.haltOnMistake = strict
        return t
    }

    private func mistakes(_ t: RecitationTracker) -> [Int: HaltReason] {
        t.state.marks.compactMapValues { if case .wrong(let note) = $0 { note.reason } else { nil } }
    }

    // MARK: - Rules

    func testCleanRecitation() {
        let t = tracker()
        let events = run(t, say(s..<(s + 20)))
        XCTAssertEqual(events.first, .identified(flatIndex: s))
        XCTAssertEqual(mistakes(t), [:])
        XCTAssertEqual(t.state.frontier, s + 20)
    }

    /// Rule 1/14: isti'adha and basmala before starting are skipped, not counted.
    func testIstiadhaAndBasmalaBeforeStart() {
        let t = tracker()
        let opening = ["أَعُوذُ", "بِاللَّهِ", "مِنَ", "الشَّيْطَانِ", "الرَّجِيمِ", "بِسْمِ", "اللَّهِ", "الرَّحْمَٰنِ", "الرَّحِيمِ"]
        let events = run(t, opening.map { ASRWord(text: $0) } + say(s..<(s + 12)))
        XCTAssertEqual(events.first, .identified(flatIndex: s))
        XCTAssertEqual(mistakes(t), [:])
        XCTAssertEqual(t.state.frontier, s + 12)
    }

    /// Rule 2: a phrase found in many places on the page waits; it locks on the first word once unique.
    func testAmbiguousRefrainWaitsThenLocksAtItsStart() {
        let refrain = at(55, 13)
        let t = tracker()
        let words = say(refrain..<at(55, 15))
        var settled: [ASRWord] = []
        var lockedAfter: Int?
        for (k, word) in words.enumerated() {
            settled.append(word)
            let events = t.ingest(ASROutput(settled: settled, open: [], trailingSilence: false), currentPages: page(refrain))
            if lockedAfter == nil, events.contains(where: { if case .identified = $0 { true } else { false } }) { lockedAfter = k + 1 }
        }
        XCTAssertGreaterThan(lockedAfter ?? .max, 4, "the 4-word refrain alone is ambiguous")
        XCTAssertEqual(t.state.start, refrain)
        XCTAssertEqual(mistakes(t), [:])
    }

    /// Rule 3: going back and repeating is free; the cursor follows.
    func testBacktrackIsFree() {
        let t = tracker()
        run(t, say(s..<(s + 12)) + say((s + 3)..<(s + 20)))
        XCTAssertEqual(mistakes(t), [:])
        XCTAssertEqual(t.state.frontier, s + 20)
        XCTAssertEqual(t.state.attempted, 20)
    }

    /// Rule 4: a mistake while repeating marks the word, though it was right the first time.
    func testMistakeDuringRepeatCounts() {
        let t = tracker()
        run(t, say(s..<(s + 12)) + say((s + 3)..<(s + 5)) + [wrongHarakat(s + 5)] + say((s + 6)..<(s + 20)))
        XCTAssertEqual(mistakes(t), [s + 5: .tashkeel])
        XCTAssertEqual(t.state.frontier, s + 20)
    }

    /// Rule 5: a counted mistake stays counted after the reciter goes back and says it right.
    func testSelfCorrectionStaysRed() {
        let t = tracker()
        run(t, say(s..<(s + 6)) + [wrongLetter(s + 6)] + say((s + 7)..<(s + 9)) + say((s + 5)..<(s + 20)))
        XCTAssertEqual(mistakes(t), [s + 6: .wrongWord])
        XCTAssertEqual(t.snapshot().mistakeCount, 1)
    }

    /// Rule 6: from a repeat, jumping straight back to the frontier is free.
    func testForwardInsideRecitedTextIsFree() {
        let t = tracker()
        run(t, say(s..<(s + 15)) + say((s + 2)..<(s + 5)) + say((s + 13)..<(s + 20)))
        XCTAssertEqual(mistakes(t), [:])
        XCTAssertEqual(t.state.frontier, s + 20)
    }

    /// Rule 7: skipping words (up to the end of the next ayah) marks them; the highlight follows.
    func testSkipMarksSkippedWords() {
        let t = tracker()
        run(t, say(s..<(s + 5)) + say((s + 7)..<(s + 20)))
        XCTAssertEqual(mistakes(t), [s + 5: .skippedWord, s + 6: .skippedWord])
        XCTAssertEqual(t.state.frontier, s + 20)
    }

    /// Rule 8: a jump further than the next ayah is ignored until the reciter comes back.
    func testFarJumpIgnoredUntilReturn() {
        let t = tracker()
        run(t, say(s..<(s + 5)) + say(at(32, 6)..<(at(32, 6) + 6)) + say((s + 5)..<(s + 15)))
        XCTAssertEqual(mistakes(t), [:])
        XCTAssertEqual(t.state.frontier, s + 15)
    }

    /// Rule 10: strict halts at the wrong word, counts it once however long the reciter keeps going.
    func testStrictHaltCountsOnce() {
        let t = tracker(strict: true)
        let first = say(s..<(s + 5)) + [wrongLetter(s + 5)] + say((s + 6)..<(s + 9))
        run(t, first, silenceAtEnd: false)
        XCTAssertEqual(t.state.frontier, s + 5)
        XCTAssertEqual(t.state.halt, .wrongWord)
        XCTAssertEqual(mistakes(t).count, 1)
        // run-up into the halted word, now right
        run(t, say((s + 3)..<(s + 12)), after: first)
        XCTAssertNil(t.state.halt)
        XCTAssertEqual(t.state.frontier, s + 12)
        XCTAssertEqual(mistakes(t), [s + 5: .wrongWord])
    }

    /// A misheard word strict mode is stuck on can be tapped (it stays hidden) and overruled: it is taken as recited.
    func testStrictHaltOverruled() {
        let t = tracker(strict: true)
        let first = say(s..<(s + 5)) + [wrongLetter(s + 5)] + say(s + 6)
        run(t, first, silenceAtEnd: false)
        XCTAssertEqual(t.state.halt, .wrongWord)
        XCTAssertNotNil(t.snapshot().mistakeInfoByPage.values.flatMap(\.values).first { $0.flatIndex == s + 5 }, "halted word is tappable")
        XCTAssertTrue(t.snapshot().revealedIDsByPage.values.allSatisfy { ids in
            db.slot(atFlatIndex: s + 5).svgElementIds.allSatisfy { !ids.contains($0) }
        }, "and still hidden")
        t.dismissMistake(flatIndex: s + 5)
        XCTAssertNil(t.state.halt)
        XCTAssertEqual(t.snapshot().mistakeCount, 0)
        run(t, say((s + 6)..<(s + 12)), after: first)
        XCTAssertEqual(t.state.frontier, s + 12)
    }

    /// Rule 11: a stutter repeat of the word just said is a backtrack.
    func testStutterIsFree() {
        let t = tracker()
        run(t, say(s..<(s + 5)) + say(s + 4) + say((s + 5)..<(s + 12)))
        XCTAssertEqual(mistakes(t), [:])
    }

    /// Rule 12: a cut-off correct start of a word, then the word, is free; a wrong start counts.
    func testFragments() throws {
        let target = s + 7   // الْعَالَمِينَ
        let gt = flat[target].groundTruth
        let fragment = ASRWord(text: String(gt.prefix(3)))
        XCTAssertTrue(normalizeArabicSkeleton(fragment.text).count < flat[target].skeleton.count)
        let free = tracker()
        run(free, say(s..<target) + [fragment] + say(target..<(s + 12)))
        XCTAssertEqual(mistakes(free), [:])

        // the cut-off letter's own harakah isn't judged: change the one before (الْعَا -> الْعُا)
        let longer = String(gt.prefix(4))
        let wrong = String(String.UnicodeScalarView(longer.unicodeScalars.map { $0.value == 0x064E ? Unicode.Scalar(0x064F)! : $0 }))
        try XCTSkipIf(wrong == longer, "fragment has no fatha to change")
        let counted = tracker()
        run(counted, say(s..<target) + [ASRWord(text: wrong)] + say(target..<(s + 12)))
        XCTAssertEqual(mistakes(counted), [target: .tashkeel])
    }

    /// Rule 13: an extra non-Quran word counts on the next Quran word.
    func testInsertionMarksNextWord() {
        let t = tracker()
        run(t, say(s..<(s + 5)) + [ASRWord(text: "مَرْحَبًا")] + say((s + 5)..<(s + 12)))
        XCTAssertEqual(mistakes(t), [s + 5: .addedWord])
        XCTAssertEqual(t.state.frontier, s + 12)
    }

    /// Rule 15: recitation carries on into the next surah, basmala optional.
    func testSurahBoundary() {
        for basmala in [false, true] {
            let t = tracker()
            let opening = basmala ? ["بِسْمِ", "اللَّهِ", "الرَّحْمَٰنِ", "الرَّحِيمِ"].map { ASRWord(text: $0) } : []
            run(t, say(at(32, 28)..<at(33, 1)) + opening + say(at(33, 1)..<at(33, 3)), pages: page(at(32, 28)))
            XCTAssertEqual(mistakes(t), [:], "basmala=\(basmala)")
            XCTAssertEqual(t.state.frontier, at(33, 3), "basmala=\(basmala)")
        }
    }

    /// Rule 17: a stopped-on word's final harakah is only wrong when the model is sure of it.
    func testWaqfEndingNeedsCertainty() {
        let last = at(32, 3) - 1   // ...الْعَالَمِينَ, end of 32:2
        let gt = flat[last].groundTruth
        let damma = String(gt.unicodeScalars.dropLast()) + "\u{064F}"
        // written: fatha; heard: damma
        for (waqf, wrong) in [
            (nil, false),
            (WaqfEvidence(emitted: 0x064F, endings: [0x064F: 0.6, 0x0652: 0.3, 0: 0.05, 0x064E: 0.05]), false),
            (WaqfEvidence(emitted: 0x064F, endings: [0x064F: 0.6, 0x064E: 0.4]), false),
            (WaqfEvidence(emitted: 0x064F, endings: [0x064F: 0.97, 0x0652: 0.01, 0: 0.01, 0x064E: 0.01]), true),
        ] as [(WaqfEvidence?, Bool)] {
            let t = tracker()
            run(t, say(s..<last) + [ASRWord(text: damma, pauseAfter: true, waqf: waqf)] + say(at(32, 3)..<(at(32, 3) + 5)))
            XCTAssertEqual(mistakes(t), wrong ? [last: .tashkeel] : [:], "waqf=\(String(describing: waqf))")
        }
    }

    /// Rule 18: a right word shows from the open (unsettled) words; a wrong one is only counted once settled.
    func testOpenWordsShowButNeverCount() {
        let t = tracker()
        let settled = say(s..<(s + 6))
        _ = run(t, settled, silenceAtEnd: false)
        let shown = t.ingest(ASROutput(settled: settled, open: say(s + 6), trailingSilence: false), currentPages: page(s))
        XCTAssertTrue(shown.contains(.shown(flatIndex: s + 6)))
        let flipped = t.ingest(ASROutput(settled: settled, open: [wrongLetter(s + 6)], trailingSilence: false), currentPages: page(s))
        XCTAssertFalse(flipped.contains { if case .mistake = $0 { true } else { false } })
        XCTAssertEqual(mistakes(t), [:])
        let counted = t.ingest(ASROutput(settled: settled + [wrongLetter(s + 6)] + say(s + 7), open: [], trailingSilence: true), currentPages: page(s))
        XCTAssertTrue(counted.contains { if case .mistake(let i, _, _) = $0 { i == s + 6 } else { false } })
    }

    /// Muqatta'at are dropped by the ASR: the opener passes when the next word is heard.
    func testOpenerPassesWhenDropped() {
        var state = TrackState()
        state.lock(at: at(32, 1))
        let words = say(s..<(s + 4)).map { ObservedWord(text: $0.text) }
        let index = QuranTextIndex(flat: flat)
        var i = 0
        while i < words.count, case .move(let move) = state.decide(words, at: i, end: true, flat: flat, index: index) {
            i += state.apply(move, flat: flat)
        }
        XCTAssertEqual(state.frontier, s + 4)
        XCTAssertEqual(state.wrongIndices, [])
    }

    /// The adapter keeps settled words append-only and takes the front end's own settled count when it has one.
    func testWordStreamUsesFrontEndSettledCount() {
        var stream = RecitationWordStream()
        var out = stream.update(words: ["a", "b", "c", "d"], pauseAfter: [1], settled: 2, trailingSilence: true)
        XCTAssertEqual(out.settled.map(\.text), ["a", "b"])
        XCTAssertEqual(out.open.map(\.text), ["c", "d"])
        XCTAssertTrue(out.settled[1].pauseAfter)
        out = stream.update(words: ["a", "X", "c", "d", "e"], pauseAfter: [], settled: 1, trailingSilence: false)
        XCTAssertEqual(out.settled.map(\.text), ["a", "b"], "settled words never change or shrink")
        XCTAssertEqual(out.open.map(\.text), ["c", "d", "e"])
        out = stream.update(words: ["a", "b", "c", "d", "e"], pauseAfter: [], trailingSilence: false)
        XCTAssertEqual(out.settled.map(\.text), ["a", "b", "c"], "no count: all but the last two")
    }
}
