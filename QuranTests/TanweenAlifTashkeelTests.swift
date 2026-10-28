import XCTest
@testable import Quran

/// 6:2 "أَجَلًا وَأَجَلٌ": the ASR spells tanween-fatha with or without its alif, which made the two words
/// differ only by a "long vowel letter" and waved a wrong harakah through as spelling.
final class TanweenAlifTashkeelTests: XCTestCase {
    private let truth = "هُوَ الَّذِي خَلَقَكُمْ مِنْ طِينٍ ثُمَّ قَضَىٰ أَجَلًا وَأَجَلٌ مُسَمًّى عِنْدَهُ ثُمَّ أَنْتُمْ تَمْتَرُونَ"

    private func halts(_ spoken: String) -> [RecitationTracker.Event] {
        let db = ReplayFixtureTests.database
        let tracker = RecitationTracker(database: db)
        let ai = db.ayahs.firstIndex { $0.surah == 6 && $0.ayahNumber == 2 }!
        var all = Array(db.ayahs[ai - 1].groundTruthWords.suffix(6))
        var events: [RecitationTracker.Event] = []
        for w in spoken.split(separator: " ").map(String.init) {
            all.append(w)
            for _ in 0..<2 { events += tracker.ingest(transcript: all.joined(separator: " "), trailingSilence: false) }
        }
        for _ in 0..<3 { events += tracker.ingest(transcript: all.joined(separator: " "), trailingSilence: true) }
        return events.filter { if case .mistake = $0 { return true } else { return false } }
    }

    func testCorrectRecitationDoesNotHalt() { XCTAssertTrue(halts(truth).isEmpty) }

    func testDammaWhereFathatanBelongsHalts() {
        XCTAssertEqual(halts(truth.replacingOccurrences(of: "أَجَلًا", with: "أَجَلٌ")).count, 1)
    }

    func testFathatanWhereDammatanBelongsHalts() {
        XCTAssertEqual(halts(truth.replacingOccurrences(of: "وَأَجَلٌ", with: "وَأَجَلًا")).count, 1)
    }

    func testFathatanWithoutItsAlifIsAccepted() {
        let h = halts(truth.replacingOccurrences(of: "أَجَلًا", with: "أَجَلً")); XCTAssertTrue(h.isEmpty, "\(h)")
    }
}

/// 6:7 قِرْطَاسٍ: the ASR writes it with ص.
final class SadForSeenTests: XCTestCase {
    private func halts(_ qirtas: String) -> Int {
        let db = ReplayFixtureTests.database
        let tracker = RecitationTracker(database: db)
        let ai = db.ayahs.firstIndex { $0.surah == 6 && $0.ayahNumber == 7 }!
        var all = Array(db.ayahs[ai - 1].groundTruthWords.suffix(6))
        var events: [RecitationTracker.Event] = []
        let spoken = "وَلَوْ نَزَّلْنَا عَلَيْكَ كِتَابًا فِي \(qirtas) فَلَمَسُوهُ بِأَيْدِيهِمْ لَقَالَ الَّذِينَ كَفَرُوا"
        var revealedQirtas = false
        for w in spoken.split(separator: " ").map(String.init) {
            all.append(w)
            for _ in 0..<2 {
                let ev = tracker.ingest(transcript: all.joined(separator: " "), trailingSilence: false)
                events += ev
                if ev.contains(where: { if case .recited(let i) = $0 { return db.flatWords[i].skeleton == "قرطاس" } else { return false } }) { revealedQirtas = true }
            }
        }
        XCTAssertTrue(revealedQirtas, qirtas)
        let h = events.filter { if case .mistake = $0 { return true } else { return false } }; return h.count
    }

    func testSadSpellingMatches() { XCTAssertEqual(halts("قِرْطَاصٍ"), 0) }
    func testSeenSpellingMatches() { XCTAssertEqual(halts("قِرْطَاسٍ"), 0) }
}
