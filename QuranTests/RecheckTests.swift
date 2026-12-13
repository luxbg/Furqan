import XCTest
@testable import Quran

/// Guards of the ASR's second look at a doubtful word (`Tier0ASR.recheck`): what it may replace without hiding a real mistake.
final class RecheckTests: XCTestCase {
    func testLetterSwapKeepsMarks() {
        XCTAssertTrue(Tier0ASR.sameMarks("مَمْلُونٍ", "مَمْنُونٍ"))  // ل for ن: may be re-read
        XCTAssertTrue(Tier0ASR.sameMarks("كَأَلْ", "كَأَنْ"))
        XCTAssertTrue(Tier0ASR.sameMarks("عَمِلُونَ", "عَامِلُونَ"))  // long alif dropped: the audio decides
    }

    func testWrongHarakaIsNotReRead() {
        XCTAssertFalse(Tier0ASR.sameMarks("نَصْبٌ", "نَصَبٌ"))     // sukun for fatha
        XCTAssertFalse(Tier0ASR.sameMarks("مَمْلُونُ", "مَمْنُونٍ"))  // damma for kasratan, with the swap
        XCTAssertFalse(Tier0ASR.sameMarks("أَعَدَ", "أَشَدَّ"))     // shadda missing
        XCTAssertFalse(Tier0ASR.sameMarks("مِنْهُمْ", "مِنْكُمْ" + "ب"))  // a letter more
    }

    func testMergeMustBridgeBothWords() {
        XCTAssertTrue(Tier0ASR.bridges("جَارِيحٌ", "جَاءَتْهَا", "رِيحٌ"))
        XCTAssertFalse(Tier0ASR.bridges("إِذَا", "يَعْمَهُونَ", "وَإِذَا"))  // would slip in a skipped يعمهون
    }
}
