import XCTest
@testable import Quran

/// Strict word-level state machine + projection, on real quran.sqlite data.
final class RecitationStateMachineTests: XCTestCase {
    static let database = QuranDatabase()
    var db: QuranDatabase { Self.database }
    var flat: [FlatWord] { db.flatWords }

    private func ayahIndex(_ surah: Int, _ n: Int) -> Int {
        db.ayahs.firstIndex { $0.surah == surah && $0.ayahNumber == n }!
    }
    private func flatIndex(_ surah: Int, _ ayah: Int, _ word: Int = 0) -> Int {
        db.flatStart(ofAyahIndex: ayahIndex(surah, ayah)) + word
    }
    /// Correctly recited observed words for flat range.
    private func say(_ range: Range<Int>) -> [ObservedWord] {
        range.map { ObservedWord(skeleton: flat[$0].skeleton, tashkeel: flat[$0].groundTruth) }
    }
    private func machine(at index: Int, provisional: Int = 0) -> RecitationStateMachine {
        var m = RecitationStateMachine()
        m.lock(at: index, provisionalWords: provisional)
        return m
    }
    private func feed(_ m: inout RecitationStateMachine, _ words: [ObservedWord], pause: Bool = false) -> RecitationStateMachine.Outcome {
        m.process(words: words, pauseAfterLast: pause, flat: flat)
    }

    func testCorrectWordsAdvanceFrontier() {
        let s = flatIndex(2, 2)
        var m = machine(at: s)
        let out = feed(&m, say(s..<(s + 5)))
        XCTAssertEqual(m.frontier, s + 5)
        XCTAssertEqual(m.cursor, s + 5)
        XCTAssertEqual(m.lastMatched, s + 4)
        XCTAssertEqual(out.matchedWords, 5)
        XCTAssertNil(m.halt)
    }

    func testWrongWordHaltsAndBlocksLaterWords() {
        let s = flatIndex(2, 2)
        var m = machine(at: s)
        _ = feed(&m, say(s..<(s + 2)))
        // word s+2 replaced by a near-miss, then correct words after it
        let bad = ObservedWord(skeleton: flat[s + 2].skeleton + "ض", tashkeel: flat[s + 2].skeleton + "ض")
        _ = feed(&m, [bad] + say((s + 3)..<(s + 5)))
        XCTAssertEqual(m.frontier, s + 2, "nothing past the wrong word advances")
        XCTAssertEqual(m.halt, .wrongWord)
        // correct word resumes
        _ = feed(&m, say((s + 2)..<(s + 4)))
        XCTAssertEqual(m.frontier, s + 4)
        XCTAssertNil(m.halt)
    }

    func testSkippedWordHalts() {
        let s = flatIndex(2, 2)
        var m = machine(at: s)
        _ = feed(&m, say(s..<(s + 1)))
        _ = feed(&m, say((s + 2)..<(s + 4)))
        XCTAssertEqual(m.frontier, s + 1)
        XCTAssertEqual(m.halt, .skippedWord)
    }

    func testTashkeelDiffHalts() {
        let s = flatIndex(2, 2)
        var m = machine(at: s)
        // strip harakat from the expected word, then add a wrong one
        let w = flat[s].groundTruth
        let wrong = w.replacingOccurrences(of: "\u{064E}", with: "\u{064F}").replacingOccurrences(of: "\u{0650}", with: "\u{064E}")
        XCTAssertNotEqual(wrong, w, "test word needs a fatha/kasra")
        _ = feed(&m, [ObservedWord(skeleton: flat[s].skeleton, tashkeel: wrong)])
        XCTAssertEqual(m.frontier, s)
        XCTAssertEqual(m.halt, .tashkeel)
        _ = feed(&m, say(s..<(s + 1)))
        XCTAssertEqual(m.frontier, s + 1)
    }

    /// The ASR put the first word's last letter onto the second word: same letters and harakat, so it matches.
    private func shiftLastLetter(_ s: Int, tashkeel: (String) -> String = { $0 }) -> [ObservedWord] {
        let a = flat[s].groundTruth, b = flat[s + 1].groundTruth
        let a2 = String(a.dropLast()), b2 = tashkeel(String(a.last!) + b)
        return [a2, b2].map { ObservedWord(skeleton: normalizeArabicSkeleton($0), tashkeel: normalizeGroundTruthTashkeel($0)) }
    }

    func testShiftedWordBoundaryMatches() {
        let s = flatIndex(2, 2)
        var m = machine(at: s)
        _ = feed(&m, shiftLastLetter(s) + say((s + 2)..<(s + 3)))
        XCTAssertEqual(m.frontier, s + 3)
        XCTAssertNil(m.halt)
    }

    func testShiftedWordBoundaryStillJudgesTashkeel() {
        let s = flatIndex(2, 2)
        var m = machine(at: s)
        let words = shiftLastLetter(s) { $0.replacingOccurrences(of: "\u{064E}", with: "\u{064F}") }
        XCTAssertNotEqual(words[1].tashkeel, shiftLastLetter(s)[1].tashkeel, "test word needs a fatha")
        _ = feed(&m, words)
        XCTAssertEqual(m.frontier, s)
        XCTAssertEqual(m.halt, .tashkeel)
    }

    func testStrictnessKnobDisablesTashkeelHalt() {
        let s = flatIndex(2, 2)
        var m = machine(at: s)
        m.strictness.haltOnTashkeel = false
        let w = flat[s].groundTruth.replacingOccurrences(of: "\u{064E}", with: "\u{064F}")
        _ = feed(&m, [ObservedWord(skeleton: flat[s].skeleton, tashkeel: w)])
        XCTAssertEqual(m.frontier, s + 1)
    }

    func testUnrelatedSpeechIgnoredNoHalt() {
        let s = flatIndex(2, 2)
        var m = machine(at: s)
        let noise = [ObservedWord(skeleton: "xyzqwerty", tashkeel: "xyzqwerty")]
        _ = feed(&m, noise + say(s..<(s + 2)))
        XCTAssertEqual(m.frontier, s + 2)
        _ = feed(&m, noise)
        XCTAssertNil(m.halt)
        XCTAssertEqual(m.frontier, s + 2)
    }

    func testBacktrackThenForwardKeepsFrontier() {
        let s = flatIndex(2, 2)
        var m = machine(at: s)
        _ = feed(&m, say(s..<(s + 8)))
        XCTAssertEqual(m.frontier, s + 8)
        // restart from word 2: two matching words relocate the cursor
        _ = feed(&m, say((s + 2)..<(s + 5)))
        XCTAssertEqual(m.cursor, s + 5)
        XCTAssertEqual(m.frontier, s + 8, "frontier never moves back")
        // can't skip past the frontier from here
        _ = feed(&m, say((s + 9)..<(s + 11)))
        XCTAssertEqual(m.frontier, s + 8)
        // continuing through the frontier advances normally
        _ = feed(&m, say((s + 5)..<(s + 10)))
        XCTAssertEqual(m.frontier, s + 10)
    }

    func testBasmalaOptionalAtSurahStart() {
        let s = flatIndex(3, 1) // starts with muqatta'at opener
        let basmala = ["بسم", "الله", "الرحمن", "الرحيم"].map { ObservedWord(skeleton: $0, tashkeel: $0) }
        var withIt = machine(at: s)
        _ = feed(&withIt, basmala + say(s..<(s + 2)))
        XCTAssertEqual(withIt.frontier, s + 2)
        var without = machine(at: s)
        _ = feed(&without, say(s..<(s + 2)))
        XCTAssertEqual(without.frontier, s + 2)
        XCTAssertNil(withIt.halt)
    }

    func testMuqattaatLetterNamesFold() {
        let folded = MuqattaatFolding.fold(["الف", "لام", "ميم", "ذلك"])
        XCTAssertEqual(folded.words, ["الم", "ذلك"])
        let words = RecitationTracker.observedWords(from: "ألف لام ميم ذلك الكتاب")
        XCTAssertEqual(words.map(\.skeleton), ["الم", "ذلك", "الكتاب"])
        // and the machine accepts the opener without tashkeel
        let s = flatIndex(2, 1)
        var m = machine(at: s)
        _ = feed(&m, [ObservedWord(skeleton: "الم", tashkeel: "الم")])
        XCTAssertEqual(m.frontier, s + 1)
        XCTAssertNil(m.halt)
    }

    func testWaqfFormAcceptedOnlyBeforePause() {
        // last word of 1:3 - pausing on it is said with sukun
        let last = flatIndex(1, 3, 1)
        let w = flat[last].groundTruth
        let paused = RecitationStateMachine.stripFinalHaraka(w) + "\u{0652}"
        XCTAssertNotEqual(paused, w)
        var m = machine(at: last)
        _ = feed(&m, [ObservedWord(skeleton: flat[last].skeleton, tashkeel: paused)], pause: false)
        XCTAssertEqual(m.halt, .tashkeel)
        var p = machine(at: last)
        _ = feed(&p, [ObservedWord(skeleton: flat[last].skeleton, tashkeel: paused)], pause: true)
        XCTAssertEqual(p.frontier, last + 1)
    }

    private func firstFlatIndex(where ok: (FlatWord) -> Bool) -> Int {
        flat.indices.first { ok(flat[$0]) && flat[$0 + 1].ayahIndex == flat[$0].ayahIndex }!
    }

    private func observed(_ tashkeel: String, pauseAfter: Bool = false) -> ObservedWord {
        ObservedWord(skeleton: normalizeArabicSkeleton(tashkeel), tashkeel: normalizeGroundTruthTashkeel(tashkeel), pauseAfter: pauseAfter)
    }

    func testPausedWordMidStreamTakesSukun() {
        // a word ending in shadda: its harakah sits before the shadda in canonical order
        let s = firstFlatIndex { $0.groundTruth.unicodeScalars.last?.value == 0x0651 }
        let paused = RecitationStateMachine.stripFinalHaraka(flat[s].groundTruth) + "\u{0651}\u{0652}"
        var m = machine(at: s)
        _ = feed(&m, [observed(paused, pauseAfter: true)] + say((s + 1)..<(s + 2)))
        XCTAssertEqual(m.frontier, s + 2, "\(flat[s].groundTruth) paused as \(paused)")
        XCTAssertNil(m.halt)
        var strict = machine(at: s)
        _ = feed(&strict, [observed(paused)] + say((s + 1)..<(s + 2)))
        XCTAssertEqual(strict.halt, .tashkeel, "no pause: the written harakah is required")
    }

    func testPausedTanweenFathaIsLongA() {
        let s = firstFlatIndex { $0.groundTruth.unicodeScalars.suffix(2).map(\.value) == [0x064B, 0x0627] }
        let gt = flat[s].groundTruth.unicodeScalars
        let paused = String(String.UnicodeScalarView(gt.dropLast(2))) + "\u{064E}ا"
        var m = machine(at: s)
        _ = feed(&m, [observed(paused, pauseAfter: true)] + say((s + 1)..<(s + 2)))
        XCTAssertEqual(m.frontier, s + 2, "\(flat[s].groundTruth) paused as \(paused)")
    }

    func testSilentFinalAlifMayBeDropped() {
        let s = flatIndex(59, 19, 3)
        XCTAssertEqual(flat[s].groundTruth, normalizeGroundTruthTashkeel("نَسُوا"))
        var m = machine(at: s)
        _ = feed(&m, [observed("نَسُو")] + say((s + 1)..<(s + 2)))
        XCTAssertEqual(m.frontier, s + 2)
        XCTAssertNil(m.halt)
        // أَنَا: the alif is only said when stopping on it
        let ana = firstFlatIndex { $0.groundTruth == normalizeGroundTruthTashkeel("أَنَا") }
        var a = machine(at: ana)
        _ = feed(&a, [observed("أَنَ")] + say((ana + 1)..<(ana + 2)))
        XCTAssertEqual(a.frontier, ana + 2)
    }

    func testSpokenFinalAlifIsNotSilent() {
        XCTAssertTrue(QuranDatabase.hasSilentFinalAlif(normalizeGroundTruthTashkeel("عَفَوْا"), uthmani: nil))
        XCTAssertFalse(QuranDatabase.hasSilentFinalAlif(normalizeGroundTruthTashkeel("دَعَوَا"), uthmani: nil), "dual")
        XCTAssertFalse(QuranDatabase.hasSilentFinalAlif(normalizeGroundTruthTashkeel("عَدُوًّا"), uthmani: nil), "tanween seat")
        XCTAssertFalse(QuranDatabase.hasSilentFinalAlif(normalizeGroundTruthTashkeel("الرِّبَا"), uthmani: "ٱلرِّبَوٰاْ"))
        XCTAssertTrue(QuranDatabase.hasSilentFinalAlif(normalizeGroundTruthTashkeel("أَنَا"), uthmani: "أَنَا۠"))
    }

    func testPauseTokenRoundTrip() {
        let t = RecitationTracker.transcript(words: ["قال", "رب", "اني"], pauseAfter: [0])
        XCTAssertEqual(t, "قال | رب اني")
        XCTAssertEqual(RecitationTracker.observedWords(from: t).map(\.pauseAfter), [true, false, false])
    }

    func testProvisionalSurvivesReciterMistakeButRejectsWhenNothingVerifies() {
        let s = flatIndex(2, 2)
        var m = machine(at: s, provisional: 4)
        let bad = ObservedWord(skeleton: flat[s].skeleton + "ض", tashkeel: flat[s].skeleton + "ض")
        XCTAssertFalse(feed(&m, [bad]).rejectProvisional, "a first-word mistake must not drop a correct lock")
        XCTAssertEqual(m.halt, .wrongWord)

        // wrong lock: 13 unrelated words, none verifying
        var wrong = machine(at: s, provisional: 4)
        let noise = (0..<13).map { ObservedWord(skeleton: "ضض\($0)", tashkeel: "ضض\($0)") }
        XCTAssertTrue(feed(&wrong, noise).rejectProvisional)

        var ok = machine(at: s, provisional: 4)
        XCTAssertFalse(feed(&ok, say(s..<(s + 2))).rejectProvisional)
        XCTAssertEqual(ok.phase, .provisional(remaining: 2))
        _ = feed(&ok, say((s + 2)..<(s + 4)))
        XCTAssertEqual(ok.phase, .locked)
    }

    func testDroppedLongVowelLetterIsASRSpellingNotAMistake() {
        // real Whisper output: "تنزل" for "تنزيل" (32:2:1)
        let s = flatIndex(32, 2)
        XCTAssertEqual(flat[s].skeleton, "تنزيل")
        var m = machine(at: s)
        _ = feed(&m, [ObservedWord(skeleton: "تنزل", tashkeel: "تَنْزِلُ")])
        XCTAssertEqual(m.frontier, s + 1)
        XCTAssertNil(m.halt)
        XCTAssertFalse(RecitationStateMachine.differsOnlyByLongVowelLetter("من", "مي"), "short words stay strict")
    }

    func testModelLetterConfusionsAreForgiven() {
        // live: صَنَعُوا heard as صَلَعُوا (11:16), حَسَنًا as حَسَدًا (11:3)
        for (surah, ayah, word, heard) in [(11, 16, 10, "صلعوا"), (11, 3, 8, "حسدا")] {
            let s = flatIndex(surah, ayah, word)
            var m = machine(at: s)
            _ = feed(&m, [ObservedWord(skeleton: heard, tashkeel: heard)])
            XCTAssertEqual(m.frontier, s + 1, "\(flat[s].skeleton) vs \(heard)")
            XCTAssertNil(m.halt)
        }
        XCTAssertTrue(RecitationStateMachine.differsByConfusableLetter("يثلون", "يثنون"))
        XCTAssertFalse(RecitationStateMachine.differsByConfusableLetter("ليستخفروا", "ليستخفوا"), "an inserted letter is not forgiven")
        XCTAssertFalse(RecitationStateMachine.differsByConfusableLetter("ما", "لا"), "short words stay strict")
        XCTAssertFalse(RecitationStateMachine.differsByConfusableLetter("كتاب", "كتاض"), "unrelated letters stay strict")
    }

    func testStoppingOnAnyWordWaivesItsLastHarakah() {
        // live: 11:5 ends الصُّدُورِ; the reciter stopped (sukun) and the ASR wrote الصُّدُورَ. Only a real pause counts:
        // joined to the next ayah the harakah is judged.
        let s = flatIndex(11, 5, 18)
        XCTAssertEqual(flat[s].skeleton, "الصدور")
        let next = ObservedWord(skeleton: "و", tashkeel: "وَ")
        var joined = machine(at: s)
        _ = feed(&joined, [ObservedWord(skeleton: "الصدور", tashkeel: "الصُّدُورَ"), next])
        XCTAssertEqual(joined.halt, .tashkeel)
        var stopped = machine(at: s)
        _ = feed(&stopped, [ObservedWord(skeleton: "الصدور", tashkeel: "الصُّدُورَ", pauseAfter: true), next])
        XCTAssertNil(stopped.halt)
        XCTAssertEqual(stopped.frontier, s + 1)
    }

    func testSplitIdghamIsOneWord() {
        // 11:14: the text spells فَإِلَّمْ as one word; the ASR hears "فَإِنْ لَمْ"
        let s = flatIndex(11, 14)
        XCTAssertEqual(flat[s].skeleton, "فالم")
        var m = machine(at: s)
        _ = feed(&m, [ObservedWord(skeleton: "فان", tashkeel: "فَإِنْ"), ObservedWord(skeleton: "لم", tashkeel: "لَمْ")])
        XCTAssertEqual(m.frontier, s + 1)
        XCTAssertNil(m.halt)
    }

    func testUnsettledLastWordIsNotJudged() {
        let s = flatIndex(32, 2, 7) // العالمين
        var m = machine(at: s)
        let truncated = ObservedWord(skeleton: "العالم", tashkeel: "الْعَالَمِ")
        _ = m.process(words: [truncated], pauseAfterLast: false, settledCount: 0, flat: flat)
        XCTAssertNil(m.halt, "last word still being spoken")
        XCTAssertEqual(m.frontier, s)
        _ = m.process(words: [truncated], pauseAfterLast: true, settledCount: 1, flat: flat)
        XCTAssertEqual(m.halt, .wrongWord)
    }

    func testStutterRepeatedWordDoesNotAdvanceOrHalt() {
        let s = flatIndex(2, 2)
        var m = machine(at: s)
        let w = say(s..<(s + 1))
        _ = feed(&m, w + w + say((s + 1)..<(s + 2)))
        XCTAssertEqual(m.frontier, s + 2)
        XCTAssertNil(m.halt)
    }

    func testRepetitionLoopCollapse() {
        let kept = HypothesisStabilizer.indicesAfterCollapsingLoops(["a", "b", "c", "b", "c", "b", "c", "d"])
        XCTAssertEqual(kept.map { ["a", "b", "c", "b", "c", "b", "c", "d"][$0] }, ["a", "b", "c", "d"])
    }

    func testStabilizerLocalAgreement() {
        XCTAssertEqual(HypothesisStabilizer.stableCount(current: ["a", "b", "c"], previous: ["a", "b", "x"], trailingSilence: false), 2)
        XCTAssertEqual(HypothesisStabilizer.stableCount(current: ["a", "b", "c"], previous: [], trailingSilence: true), 3)
    }

    // MARK: - Projection

    func testRevealIsFrontierPrefixAndHighlightIsLastMatched() {
        let s = flatIndex(1, 2)
        var m = machine(at: s)
        var snap = RecitationProgressTracker.snapshot(machine: m, database: db)
        XCTAssertTrue(snap.highlightedWordIDs.isEmpty)
        _ = feed(&m, say(s..<(s + 2)))
        snap = RecitationProgressTracker.snapshot(machine: m, database: db)
        let slot1 = db.slot(atFlatIndex: s + 1)
        XCTAssertEqual(snap.highlightedWordIDs, Set(slot1.svgElementIds))
        let page = db.slot(atFlatIndex: s).page
        let revealed = snap.revealedIDsByPage[page] ?? []
        XCTAssertTrue(Set(slot1.svgElementIds).isSubset(of: revealed))
        XCTAssertFalse(Set(db.slot(atFlatIndex: s + 2).svgElementIds).isSubset(of: revealed))
    }

    func testHaltedWordStaysHiddenAndIsFlagged() {
        let s = flatIndex(1, 2)
        var m = machine(at: s)
        _ = feed(&m, say(s..<(s + 1)))
        let bad = ObservedWord(skeleton: flat[s + 1].skeleton + "ض", tashkeel: flat[s + 1].skeleton + "ض")
        _ = feed(&m, [bad])
        let snap = RecitationProgressTracker.snapshot(machine: m, database: db)
        let ids = Set(db.slot(atFlatIndex: s + 1).svgElementIds)
        XCTAssertEqual(snap.errorWordIDs, ids)
        let page = db.slot(atFlatIndex: s + 1).page
        XCTAssertTrue(ids.isDisjoint(with: snap.revealedIDsByPage[page] ?? []))
    }

    /// Per-word pages stay inside each ayah's page range, and the
    /// per-page flat index covers every word exactly once (this mushaf
    /// print never splits an ayah across pages, but the projection must
    /// not assume that).
    func testPerWordPagesConsistent() {
        var seen = 0
        for (page, indices) in db.flatIndicesByPage {
            seen += indices.count
            for i in indices {
                let ayah = db.ayahs[flat[i].ayahIndex]
                XCTAssertTrue((ayah.startPage...ayah.endPage).contains(page), "word \(i) on page \(page) outside ayah range")
            }
        }
        XCTAssertEqual(seen, flat.count)
    }

    func testFusedGlyphRevealsOnlyWhenAllSharingWordsRecited() {
        // find a fused pair: consecutive flat words sharing svg ids
        guard let f = (0..<(flat.count - 1)).first(where: {
            let a = db.slot(atFlatIndex: $0).svgElementIds
            return !a.isEmpty && a == db.slot(atFlatIndex: $0 + 1).svgElementIds && flat[$0].ayahIndex == flat[$0 + 1].ayahIndex
        }) else { return XCTFail("no fused glyph found") }
        var m = machine(at: f)
        _ = feed(&m, say(f..<(f + 1)))
        var snap = RecitationProgressTracker.snapshot(machine: m, database: db)
        let ids = Set(db.slot(atFlatIndex: f).svgElementIds)
        let page = db.slot(atFlatIndex: f).page
        XCTAssertTrue(ids.isDisjoint(with: snap.revealedIDsByPage[page] ?? []), "first half of a fused glyph must not reveal it")
        XCTAssertTrue(snap.highlightedWordIDs.isEmpty)
        _ = feed(&m, say((f + 1)..<(f + 2)))
        snap = RecitationProgressTracker.snapshot(machine: m, database: db)
        XCTAssertTrue(ids.isSubset(of: snap.revealedIDsByPage[page] ?? []))
    }

    // MARK: - Invariants

    func testRandomStreamsKeepInvariants() {
        var rng = SystemRandomNumberGenerator()
        for _ in 0..<40 {
            let s = Int.random(in: 0..<(flat.count - 200), using: &rng)
            var m = machine(at: s)
            var prevFrontier = s
            for _ in 0..<30 {
                var words: [ObservedWord] = []
                for _ in 0..<Int.random(in: 1...6, using: &rng) {
                    switch Int.random(in: 0..<4, using: &rng) {
                    case 0: // next expected
                        words += say(m.frontier..<min(m.frontier + 1, flat.count))
                    case 1: // random earlier word
                        let i = Int.random(in: max(0, s)..<max(s + 1, m.frontier + 1), using: &rng)
                        words += say(i..<(i + 1))
                    case 2: // random far word
                        let i = Int.random(in: 0..<flat.count, using: &rng)
                        words += say(i..<(i + 1))
                    default:
                        words.append(ObservedWord(skeleton: "ضضض", tashkeel: "ضضض"))
                    }
                }
                _ = feed(&m, words)
                XCTAssertGreaterThanOrEqual(m.frontier, prevFrontier)
                XCTAssertLessThanOrEqual(m.frontier - prevFrontier, words.count * 2)
                XCTAssertTrue(m.start <= m.cursor && m.cursor <= m.frontier)
                if let l = m.lastMatched { XCTAssertTrue(l >= m.start && l < m.frontier) }
                prevFrontier = m.frontier
            }
        }
    }
}
