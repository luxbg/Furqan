import XCTest
@testable import Quran

/// Audio-free end-to-end: simulates a reciter + Whisper (rolling window,
/// last-word instability, trailing silence) over real surah text with
/// injected mistakes, and checks the tracker's halts / metrics.
final class SyntheticRecitationTests: XCTestCase {
    static let database = QuranDatabase()
    var db: QuranDatabase { Self.database }

    enum Mutation {
        case wrong(String)      // replace word with this skeleton (near-miss)
        case skip               // never say it
        case tashkeel           // right letters, wrong harakah
    }

    /// Spoken words (skeleton, tashkeel) for flat range, with mutations keyed by flat index.
    private func script(_ range: Range<Int>, _ mutations: [Int: Mutation] = [:]) -> [(String, String)] {
        var out: [(String, String)] = []
        for i in range {
            let w = db.flatWords[i]
            switch mutations[i] {
            case .skip: continue
            case .wrong(let s): out.append((s, s))
            case .tashkeel:
                let wrong = w.groundTruth.replacingOccurrences(of: "\u{064E}", with: "\u{064F}")
                    .replacingOccurrences(of: "\u{0650}", with: "\u{064E}")
                    .replacingOccurrences(of: "\u{064F}", with: "\u{0650}")
                out.append((w.skeleton, wrong == w.groundTruth ? w.groundTruth + "\u{064B}" : wrong))
            case nil: out.append((w.skeleton, w.groundTruth))
            }
        }
        return out
    }

    /// Frames at 0.25 s; the reciter says 0.7 words per frame (~2.8 words/s). The decode
    /// shows the last 20 words; the last visible word is sometimes
    /// truncated (instability) unless speech has ended.
    private func frames(_ spoken: [(String, String)], unstableLastWord: Bool = true) -> [HypothesisFrame] {
        var frames: [HypothesisFrame] = []
        var said = 0.0
        var t = 0.0
        while Int(said) < spoken.count {
            said += 0.7
            t += 0.25
            let n = min(spoken.count, Int(said))
            var window = Array(spoken[max(0, n - 20)..<n])
            if unstableLastWord, n < spoken.count, let last = window.last, last.0.count > 2, Int(t * 4) % 3 == 0 {
                window[window.count - 1] = (String(last.0.dropLast()), String(last.1.dropLast(2)))
            }
            frames.append(HypothesisFrame(t: t, transcript: window.map(\.1).joined(separator: " "), trailingSilence: false, minTokenP: nil))
        }
        // utterance ends: a few silent re-decodes of the final window
        let tail = Array(spoken.suffix(20))
        for _ in 0..<3 {
            t += 0.25
            frames.append(HypothesisFrame(t: t, transcript: tail.map(\.1).joined(separator: " "), trailingSilence: true, minTokenP: nil))
        }
        return frames
    }

    private func flat(_ surah: Int, _ ayah: Int, _ word: Int = 0) -> Int {
        db.flatStart(ofAyahIndex: db.ayahs.firstIndex { $0.surah == surah && $0.ayahNumber == ayah }!) + word
    }

    func testCleanRecitationOfAsSajdahHasNoFalseHalts() {
        let start = flat(32, 1), end = flat(32, 11)
        let tracker = RecitationTracker(database: db)
        let events = RecitationReplay.run(frames: frames(script(start..<end)), tracker: tracker)
        let halts = events.filter { if case .halted = $0.event { return true } else { return false } }
        XCTAssertTrue(halts.isEmpty, "false halts: \(halts)")
        XCTAssertGreaterThanOrEqual(tracker.machine.frontier, end - 1, "should reach the end (last word may hold until silence)")
        XCTAssertTrue(tracker.isLocked)
    }

    func testInjectedMistakesAllHaltAndNothingElse() {
        let start = flat(32, 1), end = flat(32, 12)
        let mutations: [Int: Mutation] = [
            flat(32, 3, 2): .wrong(db.flatWords[flat(32, 3, 2)].skeleton + "ن"),
            flat(32, 5, 1): .skip,
            flat(32, 8, 3): .tashkeel,
        ]
        // The reciter re-says a halted word correctly (as a real reciter
        // would after a mistake), so the session continues.
        var spoken: [(String, String)] = []
        for i in start..<end {
            if case .skip? = mutations[i] {
                spoken += script((i + 1)..<(i + 2)) // jumps ahead...
                spoken += script(i..<(i + 1))       // ...then goes back for it
            } else if mutations[i] != nil {
                spoken += script(i..<(i + 1), mutations)
                spoken += script(i..<(i + 1)) // correction
            } else {
                spoken += script(i..<(i + 1))
            }
        }
        let tracker = RecitationTracker(database: db)
        let events = RecitationReplay.run(frames: frames(spoken), tracker: tracker)
        let expectation = ReplayExpectation(startSurah: 32, startAyah: 1, mistakes: [
            InjectedMistake(surah: 32, ayah: 3, word: 3, kind: "wrong"),
            InjectedMistake(surah: 32, ayah: 5, word: 2, kind: "skip"),
            InjectedMistake(surah: 32, ayah: 8, word: 4, kind: "tashkeel"),
        ])
        let m = RecitationReplay.metrics(events: events, expectation: expectation, database: db)
        print("[synthetic] \(m)")
        XCTAssertEqual(m.missed.count, 0, "missed: \(m.missed)")
        XCTAssertEqual(m.falseHalts, [], "false halts")
        XCTAssertGreaterThanOrEqual(m.finalFrontier, end - 1, "corrections let the session finish")
    }

    func testNothingPastAHaltedWordEverReveals() {
        let start = flat(32, 1)
        let bad = flat(32, 2, 1)
        // wrong word, then the reciter just keeps going and never corrects
        let spoken = script(start..<(start + 40), [bad: .wrong(db.flatWords[bad].skeleton + "ن")])
        let tracker = RecitationTracker(database: db)
        let events = RecitationReplay.run(frames: frames(spoken), tracker: tracker)
        XCTAssertEqual(tracker.machine.frontier, bad, "frontier must stay on the halted word")
        XCTAssertEqual(tracker.machine.halt, .wrongWord)
        let maxRecited = events.compactMap { e -> Int? in if case .recited(let i) = e.event { return i } else { return nil } }.max()
        XCTAssertEqual(maxRecited, bad - 1)
    }

    func testMidSurahStartLocksAtRightPlace() {
        let start = flat(32, 4, 0)
        let tracker = RecitationTracker(database: db)
        let events = RecitationReplay.run(frames: frames(script(start..<(start + 30))), tracker: tracker)
        guard case .identified(let index, _)? = events.first(where: { if case .identified = $0.event { return true } else { return false } })?.event else {
            return XCTFail("never locked")
        }
        XCTAssertEqual(db.flatWords[index].surah, 32)
        XCTAssertEqual(db.flatWords[index].ayahNumber, 4)
        XCTAssertGreaterThan(tracker.machine.frontier, index + 5)
    }

    func testCrossesSurahBoundaryWithAndWithoutBasmala() {
        let startA = flat(32, 29) // last ayahs of As-Sajdah
        let end = flat(33, 3)
        for basmala in [false, true] {
            var spoken = script(startA..<flat(33, 1))
            if basmala { spoken += ["بسم", "الله", "الرحمن", "الرحيم"].map { ($0, $0) } }
            spoken += script(flat(33, 1)..<end)
            let tracker = RecitationTracker(database: db)
            _ = RecitationReplay.run(frames: frames(spoken), tracker: tracker)
            XCTAssertGreaterThanOrEqual(tracker.machine.frontier, end - 1, "basmala=\(basmala)")
            XCTAssertNil(tracker.machine.halt, "basmala=\(basmala)")
        }
    }
}
