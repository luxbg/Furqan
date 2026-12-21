import XCTest
@testable import Quran

/// `compare`'s stub answer is `.mistake` and the others' is `false`, so every test expecting those also carries a
/// positive control: a matcher that always says no must not pass.
final class ArabicMatchTests: XCTestCase {
    private func check(_ heard: String, _ ref: String, alt: String? = nil, _ mode: CompareMode, _ want: CompareResult,
                       whitelist: [LetterConfusion] = [], file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(ArabicMatch.compare(heard, ref: ref, alt: alt, mode: mode, whitelist: whitelist), want,
                       "compare(«\(heard)», «\(ref)», \(mode))", file: file, line: line)
    }

    /// Connected.
    private func check(_ heard: String, _ ref: String, alt: String? = nil, _ want: CompareResult,
                       whitelist: [LetterConfusion] = [], file: StaticString = #filePath, line: UInt = #line) {
        check(heard, ref, alt: alt, .connected, want, whitelist: whitelist, file: file, line: line)
    }

    // MARK: Hamza

    func testHamzaVowelDistinguishes() {
        check("إِنَّ", "إِنَّ", .correct)
        check("إِنَّ", "أَنَّ", .mistake)
        check("أَنَّ", "إِنَّ", .mistake)
        check("أَنَّ", "أُنَّ", .mistake)
    }

    func testHamzaSeatIgnoredWhenVowelled() {
        check("سُئِلَ", "سُءِلَ", .correct)
        check("سُءِلَ", "سُئِلَ", .correct)
        check("يَسْأَلُ", "يَسْءَلُ", .correct)
        check("سُئَلَ", "سُءِلَ", .mistake)
    }

    func testUnvowelledHamzaSeatDecides() {
        check("إن", "إن", .correct)
        check("إن", "أن", .mistake)
        check("أن", "إن", .mistake)
        check("أمْ", "أَمْ", .correct)
        check("أَمْ", "أمْ", .correct)
        check("إمْ", "أَمْ", .mistake)
        check("أَمْ", "إمْ", .mistake)
    }

    /// A folded hamza (as `groundTruthWords` does) would pass this.
    func testBareAlifIsNotHamza() {
        check("أَنَّ", "أَنَّ", .correct)
        check("اَنَّ", "أَنَّ", .mistake)
    }

    // MARK: ى / ا / ي endings

    func testAlifMaqsuraAfterFathaIsAlif() {
        check("عَلَى", "عَلَا", .correct)
        check("عَلَا", "عَلَى", .correct)
        check("مُوسَا", "مُوسَى", .correct)
        check("عَلَيْ", "عَلَى", .mistake)
        check("عَلَي", "عَلَى", .mistake)
    }

    func testAlifMaqsuraAfterKasraIsYa() {
        check("فِي", "فِى", .correct)
        check("فِى", "فِي", .correct)
        check("فَا", "فِي", .mistake)
        check("فِي", "فَا", .mistake)
        check("فِا", "فِى", .mistake)
    }

    // MARK: Marks

    func testWrongFinalHarakahConnected() {
        check("خَلَقَ", "خَلَقَ", .correct)
        check("خَلَقُ", "خَلَقَ", .mistake)
        check("خَلَقِ", "خَلَقَ", .mistake)
        check("خَلَق", "خَلَقَ", .mistake)
    }

    func testWrongInternalHarakah() {
        check("خَلَقَ", "خَلَقَ", .correct)
        for mode in [CompareMode.connected, .stop, .provisionalEnd] {
            check("خَلِقَ", "خَلَقَ", mode, .mistake)
            check("خُلَقَ", "خَلَقَ", mode, .mistake)
        }
    }

    func testMissingShadda() {
        check("الرَّحِيمِ", "الرَّحِيمِ", .correct)
        check("الرَحِيمِ", "الرَّحِيمِ", .mistake)
        check("الرَّحِيمِ", "الرَحِيمِ", .mistake)
        check("لَعَلَهُمْ", "لَعَلَّهُمْ", .mistake)
    }

    func testNoMarkEqualsSukunOnNonFinalLetters() {
        check("يَومِ", "يَوْمِ", .correct)
        check("يَوْمِ", "يَومِ", .correct)
        check("خَلقَ", "خَلَقَ", .mistake)
    }

    /// Canonical equivalence hides this in Swift `==`, so build both scalar orders explicitly.
    func testShaddaAndVowelInEitherScalarOrder() {
        let shaddaFirst = "\u{0631}\u{0651}\u{064E}\u{0628}\u{0650}\u{0651}"
        let vowelFirst = "\u{0631}\u{064E}\u{0651}\u{0628}\u{0651}\u{0650}"
        for mode in [CompareMode.connected, .stop, .provisionalEnd] {
            check(shaddaFirst, vowelFirst, mode, .correct)
            check(vowelFirst, shaddaFirst, mode, .correct)
        }
        let wrongVowel = "\u{0631}\u{064F}\u{0651}\u{0628}\u{0651}\u{0650}"
        check(wrongVowel, shaddaFirst, .mistake)
        XCTAssertTrue(ArabicMatch.isFragment("\u{0631}\u{064E}\u{0651}", of: shaddaFirst))
    }

    // MARK: Normalisation

    func testScriptDifferencesNormalised() {
        check("ٱلرَّحِيمِ", "الرَّحِيمِ", .correct)
        check("اللَّـهُ", "اللَّهُ", .correct)
        check("رَيْبَۛ", "رَيْبَ", .correct)
        check("الرَّحْمَانِ", "الرَّحْمَٰنِ", .correct)
        check("اسْتَوَى", "اسْتَوَىٰ", .correct)
        check("اسْتَوَا", "اسْتَوَىٰ", .correct)
    }

    // MARK: Waqf

    func testStopFormsFromTheSpec() {
        check("عَلِيمَا", "عَلِيمًا", .stop, .correct)
        check("نَسْتَعِينْ", "نَسْتَعِينُ", .stop, .correct)
        check("رَحْمَهْ", "رَحْمَةٌ", .stop, .correct)
        check("رَحْمَهْ", "رَحْمَةً", .stop, .correct)
        check("هُدَى", "هُدًى", .stop, .correct)
        check("هُدَا", "هُدًى", .stop, .correct)
    }

    func testStopAcceptsTanweenDammAndKasrAsSukunOrNone() {
        check("غَفُورْ", "غَفُورٌ", .stop, .correct)
        check("غَفُور", "غَفُورٌ", .stop, .correct)
        check("شَفِيعْ", "شَفِيعٍ", .stop, .correct)
        check("شَفِيع", "شَفِيعٍ", .stop, .correct)
    }

    func testStopIgnoresFinalHarakahAndAcceptsConnectedForm() {
        check("خَلَقَ", "خَلَقَ", .stop, .correct)
        check("خَلَقْ", "خَلَقَ", .stop, .correct)
        check("خَلَقُ", "خَلَقَ", .stop, .mistake)  // another vowel clearly said is wrong even at a stop
        check("وَسَبْعَ", "وَسَبْعِ", .stop, .mistake)
        check("بَقَرَاتِ", "بَقَرَاتٍ", .stop, .correct)  // tanween is its vowel
        check("مِنَ", "مِنْ", .stop, .correct)  // a sukun reference has no vowel to contradict
        check("عَلِيمًا", "عَلِيمًا", .stop, .correct)
    }

    func testStopFormsAreMistakesWhenConnected() {
        check("نَسْتَعِينُ", "نَسْتَعِينُ", .correct)
        check("عَلِيمَا", "عَلِيمًا", .mistake)
        check("نَسْتَعِينْ", "نَسْتَعِينُ", .mistake)
        check("رَحْمَهْ", "رَحْمَةٌ", .mistake)
        check("هُدَا", "هُدًى", .mistake)
        check("شَفِيعْ", "شَفِيعٍ", .mistake)
    }

    func testWrongLettersOrInternalMarksAtStop() {
        check("نَسْتَعِينْ", "نَسْتَعِينُ", .stop, .correct)
        check("نَسْتَعِيمْ", "نَسْتَعِينُ", .stop, .mistake)
        check("نَسْتَعَينْ", "نَسْتَعِينُ", .stop, .mistake)
        check("رَحْمَتْ", "رَحْمَةٌ", .stop, .mistake)
    }

    /// The stop forms each go one way only.
    func testStopFoldsAreNotSymmetricOrGeneral() {
        check("رَحْمَهْ", "رَحْمَةٌ", .stop, .correct)
        check("فِيةِ", "فِيهِ", .stop, .mistake)
        check("خَلَقَا", "خَلَقَ", .stop, .mistake)
        check("غَفُورَا", "غَفُورٌ", .stop, .mistake)
    }

    func testProvisionalEndGrades() {
        check("خَلَقَ", "خَلَقَ", .provisionalEnd, .correct)
        check("خَلَقُ", "خَلَقَ", .provisionalEnd, .pending)
        check("خَلَقْ", "خَلَقَ", .provisionalEnd, .pending)
        check("خَلَق", "خَلَقَ", .provisionalEnd, .pending)
        check("عَلِيمَا", "عَلِيمًا", .provisionalEnd, .pending)
        check("رَحْمَهْ", "رَحْمَةٌ", .provisionalEnd, .pending)
        check("خَلَصَ", "خَلَقَ", .provisionalEnd, .mistake)
    }

    // MARK: Plain / alt

    func testPassesAgainstEitherReference() {
        let plain = "رَبِّ", alt = "رَّبِّ"
        check(plain, plain, alt: alt, .correct)
        check(alt, plain, alt: alt, .correct)
        check(alt, plain, .mistake)
        check("رُبِّ", plain, alt: alt, .mistake)
        check("رَّبِّ", plain, alt: alt, .provisionalEnd, .correct)
        check("رَّبِّ", plain, alt: alt, .stop, .correct)
    }

    // MARK: Whitelist

    func testWhitelistForgivesConfiguredLettersInEitherDirection() {
        let pair = [LetterConfusion(a: "س", b: "ص")]
        check("سِرَاطَ", "صِرَاطَ", .mistake)
        check("سِرَاطَ", "صِرَاطَ", .correct, whitelist: pair)
        check("صِرَاطَ", "سِرَاطَ", .correct, whitelist: pair)
    }

    func testWhitelistForgivesNothingElse() {
        let pair = [LetterConfusion(a: "س", b: "ص")]
        check("صِرَاطَ", "صِرَاطَ", .correct, whitelist: pair)
        check("طِرَاطَ", "صِرَاطَ", .mistake, whitelist: pair)
        check("سَرَاطَ", "صِرَاطَ", .mistake, whitelist: pair)
    }

    func testWhitelistAppliesToFragmentAndSameLetters() {
        let pair = [LetterConfusion(a: "س", b: "ص")]
        XCTAssertFalse(ArabicMatch.isFragment("سِ", of: "صِرَاطَ"))
        XCTAssertTrue(ArabicMatch.isFragment("سِ", of: "صِرَاطَ", whitelist: pair))
        XCTAssertFalse(ArabicMatch.sameLetters("سِرَاطَ", "صِرَاطَ"))
        XCTAssertTrue(ArabicMatch.sameLetters("سِرَاطَ", "صِرَاطَ", whitelist: pair))
    }

    // MARK: Fragments

    func testFragmentCases() {
        for fragment in ["خَ", "خْ", "خَلَ", "خَلْ", "خَل"] {
            XCTAssertTrue(ArabicMatch.isFragment(fragment, of: "خَلَقَ"), fragment)
        }
    }

    func testNotAFragment() {
        XCTAssertTrue(ArabicMatch.isFragment("خَلْ", of: "خَلَقَ"))
        XCTAssertFalse(ArabicMatch.isFragment("خَلِ", of: "خَلَقَ"), "wrong vowel on the last letter")
        XCTAssertFalse(ArabicMatch.isFragment("خُلْ", of: "خَلَقَ"), "wrong vowel inside")
        XCTAssertFalse(ArabicMatch.isFragment("لَقَ", of: "خَلَقَ"), "not a prefix")
        XCTAssertFalse(ArabicMatch.isFragment("خَلَقَ", of: "خَلَقَ"), "not shorter")
        XCTAssertFalse(ArabicMatch.isFragment("خَلَق", of: "خَلَقَ"), "same letters, not shorter")
        XCTAssertFalse(ArabicMatch.isFragment("خَلَقَتْ", of: "خَلَقَ"), "longer")
    }

    func testFragmentShaddaOnLastLetter() {
        XCTAssertTrue(ArabicMatch.isFragment("رَبِّ", of: "رَبِّكَ"))
        XCTAssertTrue(ArabicMatch.isFragment("رَبْ", of: "رَبِّكَ"))
        XCTAssertFalse(ArabicMatch.isFragment("رَبَّ", of: "رَبِّكَ"))
    }

    func testFragmentNormalisesHamzaSeat() {
        XCTAssertTrue(ArabicMatch.isFragment("سُءِ", of: "سُئِلَ"))
        XCTAssertFalse(ArabicMatch.isFragment("سُءَ", of: "سُئِلَ"))
    }

    // MARK: sameLetters

    func testSameLetters() {
        XCTAssertTrue(ArabicMatch.sameLetters("خَلَقَ", "خَلَقَ"))
        XCTAssertTrue(ArabicMatch.sameLetters("خَلِقُ", "خَلَقَ"), "marks ignored")
        XCTAssertTrue(ArabicMatch.sameLetters("خلق", "خَلَقَ"))
        XCTAssertTrue(ArabicMatch.sameLetters("سُئِلَ", "سُءِلَ"), "seat")
        XCTAssertTrue(ArabicMatch.sameLetters("الرَّحْمَانِ", "الرَّحْمَٰنِ"), "dagger alef")
        XCTAssertTrue(ArabicMatch.sameLetters("عَلَى", "عَلَا"))
        XCTAssertFalse(ArabicMatch.sameLetters("خَلَصَ", "خَلَقَ"))
        XCTAssertFalse(ArabicMatch.sameLetters("خَلْ", "خَلَقَ"), "prefix only")
    }

    // MARK: The whole text

    /// Reported as one count so a broken matcher fails once, not 77k times.
    private func assertAll(_ what: String, _ passes: (RefWord) -> Bool, file: StaticString = #filePath, line: UInt = #line) {
        let failures = Q.reference.words.filter { !passes($0) }
        XCTAssertEqual(failures.count, 0, "\(what); first: \(failures.prefix(5).map(\.plain))", file: file, line: line)
    }

    func testEveryReferenceWordMatchesItself() {
        for mode in [CompareMode.connected, .stop, .provisionalEnd] {
            assertAll("plain vs itself, \(mode)") { ArabicMatch.compare($0.plain, ref: $0.plain, alt: $0.alt, mode: mode) == .correct }
            assertAll("alt vs itself, \(mode)") { ArabicMatch.compare($0.alt, ref: $0.plain, alt: $0.alt, mode: mode) == .correct }
        }
    }

    func testEveryReferenceWordHasSameLettersAsItsAlt() {
        assertAll("sameLetters(plain, alt)") { ArabicMatch.sameLetters($0.plain, $0.alt) }
    }

    /// Cuts a word into letter + its marks. A dagger alef is a letter here, except after ى where it's dropped.
    private func clusters(_ text: String) -> [String] {
        var out: [String] = []
        for scalar in text.unicodeScalars {
            if (0x064B...0x0652).contains(scalar.value), !out.isEmpty {
                out[out.count - 1].unicodeScalars.append(scalar)
            } else {
                out.append(String(scalar))
            }
        }
        return out
    }

    func testEveryProperPrefixOfEveryWordIsAFragment() {
        let dropsDagger = "\u{0649}\u{0670}"
        assertAll("prefix is a fragment") { word in
            let parts = clusters(word.plain)
            guard parts.count >= 2, !word.plain.contains(dropsDagger) else { return true }
            return ArabicMatch.isFragment(parts[0], of: word.plain)
                && ArabicMatch.isFragment(parts.dropLast().joined(), of: word.plain)
        }
    }
}
