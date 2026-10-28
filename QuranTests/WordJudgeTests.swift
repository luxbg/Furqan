import XCTest
@testable import Quran

/// Word comparison: the ASR's spelling variants match, real differences don't.
final class WordJudgeTests: XCTestCase {
    private func fw(_ text: String, ayah: Int = 0, silentAlif: Bool = false, surah: Int = 2, ayahNumber: Int = 5, index: Int = 1) -> FlatWord {
        let gt = normalizeGroundTruthTashkeel(text)
        return FlatWord(ayahIndex: ayah, surah: surah, ayahNumber: ayahNumber, wordIndexInAyah: index,
                        skeleton: normalizeArabicSkeleton(text), groundTruth: gt, groundTruthAlt: gt, silentFinalAlif: silentAlif)
    }

    private func heard(_ texts: String...) -> [ObservedWord] { texts.map { ObservedWord(text: $0) } }

    private func match(_ words: [ObservedWord], _ flat: [FlatWord]) -> WordJudge.Match? {
        WordJudge.match(words, at: 0, expected: 0, flat: flat)
    }

    func testExactAndSplitAndJoined() {
        XCTAssertEqual(match(heard("إِنَّمَا"), [fw("إِنَّمَا")]), .init(observed: 1, expected: 1, loose: false))
        XCTAssertEqual(match(heard("إِنَّ", "مَا"), [fw("إِنَّمَا")]), .init(observed: 2, expected: 1, loose: false))
        XCTAssertEqual(match(heard("يَابُنَيَّ"), [fw("يَا"), fw("بُنَيَّ")]), .init(observed: 1, expected: 2, loose: false))
        XCTAssertEqual(match(heard("الْحَمْ", "دُلِلَّهِ"), [fw("الْحَمْدُ"), fw("لِلَّهِ")]), .init(observed: 2, expected: 2, loose: false))
    }

    func testSpellingVariants() {
        XCTAssertEqual(match(heard("نَسُو"), [fw("نَسُوا", silentAlif: true)])?.loose, false, "silent final alif")
        XCTAssertNotNil(match(heard("قِرْطَاصٍ"), [fw("قِرْطَاسٍ")]), "ص written for س")
        XCTAssertEqual(match(heard("تَنْزِلُ"), [fw("تَنْزِيلُ")])?.loose, true, "dropped long vowel: spelling only")
        XCTAssertEqual(match(heard("فَإِنْ", "لَمْ"), [fw("فَإِلَّمْ")])?.observed, 2, "idgham split back out")
        XCTAssertNil(match(heard("مَن"), [fw("مِي")]), "short words stay strict")
    }

    func testModelLetterMixUpsAreNotForgiven() {
        XCTAssertNil(match(heard("يَثْلُونَ"), [fw("يَثْنُونَ")]), "rule 16: any letter difference is a mistake")
    }

    func testMuqattaatLetterNames() {
        let opener = fw("الم", surah: 2, ayahNumber: 1, index: 0)
        XCTAssertEqual(match(heard("أَلِف", "لَام", "مِيم"), [opener])?.observed, 3)
    }

    func testTashkeelAndPause() {
        let w = fw("الْعَالَمِينَ")
        let m = WordJudge.Match(observed: 1, expected: 1, loose: false)
        func ok(_ text: String, pause: Bool, waqf: WaqfEvidence? = nil) -> Bool {
            WordJudge.tashkeelAcceptable([ObservedWord(text: text, waqf: waqf)], at: 0, match: m, expected: 0, flat: [w],
                                         atPause: pause, strictness: RecitationStrictness())
        }
        XCTAssertTrue(ok("الْعَالَمِينَ", pause: false))
        XCTAssertFalse(ok("الْعَالَمِينُ", pause: false), "wrong final harakah mid-flow")
        XCTAssertTrue(ok("الْعَالَمِينْ", pause: true), "sukun at a stop")
        XCTAssertTrue(ok("الْعَالَمِينُ", pause: true), "unsure model at a stop: accepted")
        XCTAssertFalse(ok("الْعَالَمِينُ", pause: true, waqf: WaqfEvidence(emitted: 0x064F, endings: [0x064F: 0.99])), "sure: wrong")
        XCTAssertFalse(ok("الْعُالَمِينَ", pause: true), "an inner harakah is judged at a stop too")
        XCTAssertTrue(ok("العالمين", pause: false), "no marks = no evidence")
    }

    func testFragments() {
        let w = fw("الْعَالَمِينَ")
        XCTAssertTrue(WordJudge.isFragment(ObservedWord(text: "الْعَ"), of: w))
        XCTAssertFalse(WordJudge.isFragment(ObservedWord(text: "الْعَالَمِينَ"), of: w))
        XCTAssertTrue(WordJudge.fragmentTashkeelAcceptable(ObservedWord(text: "الْعُ"), of: w, strictness: .init()), "last letter not judged")
        XCTAssertFalse(WordJudge.fragmentTashkeelAcceptable(ObservedWord(text: "الْعُا"), of: w, strictness: .init()))
    }

    func testFinalHarakah() {
        XCTAssertEqual(WordJudge.finalHarakah("رَبُّ"), 0x064F, "shadda aside")
        XCTAssertEqual(WordJudge.finalHarakah("عَلِيمًا".unicodeScalars.dropLast().map(String.init).joined()), 0x064B)
        XCTAssertNil(WordJudge.finalHarakah("من"))
    }

    func testExemptPhrases() {
        let words = heard("أَعُوذُ", "بِاللَّهِ", "مِنَ", "الشَّيْطَانِ", "الرَّجِيمِ")
        XCTAssertEqual(WordJudge.phrase(.istiadha, in: words, at: 0, end: true), .length(5))
        XCTAssertEqual(WordJudge.phrase(.basmala, in: heard("بِسْمِ"), at: 0, end: false), .needMore)
        XCTAssertNil(WordJudge.phrase(.sadaqa, in: heard("قَالَ"), at: 0, end: true))
    }
}
