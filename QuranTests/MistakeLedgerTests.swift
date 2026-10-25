import XCTest
@testable import Quran

final class MistakeLedgerTests: XCTestCase {
    func testFlagThatPersistsIsCounted() {
        var ledger = MistakeLedger()
        for _ in 1..<MistakeLedger.confirmTicks { XCTAssertTrue(ledger.tick(flagged: [7]).isEmpty) }
        XCTAssertEqual(ledger.tick(flagged: [7]), [7])
        XCTAssertEqual(ledger.count, 1)
    }

    func testRetractedFlagIsHallucinationAndNeverCounts() {
        var ledger = MistakeLedger()
        ledger.tick(flagged: [7])
        ledger.tick(flagged: [7])
        ledger.tick(flagged: [])
        ledger.tick(flagged: [7])
        ledger.tick(flagged: [7])
        XCTAssertEqual(ledger.count, 0)
    }

    func testCountedMistakeIsPermanentAndCountedOnce() {
        var ledger = MistakeLedger()
        for _ in 0..<MistakeLedger.confirmTicks { ledger.tick(flagged: [3]) }
        for _ in 0..<5 { ledger.tick(flagged: []) }
        for _ in 0..<5 { ledger.tick(flagged: [3]) }
        XCTAssertEqual(ledger.confirmed, [3])
    }

    func testDismissedMistakeStaysUncounted() {
        var ledger = MistakeLedger()
        for _ in 0..<MistakeLedger.confirmTicks { ledger.tick(flagged: [3]) }
        ledger.dismiss(3)
        XCTAssertEqual(ledger.count, 0)
        for _ in 0..<5 { ledger.tick(flagged: [3]) }
        ledger.confirm([3])
        XCTAssertEqual(ledger.count, 0)
    }

    func testAccuracyFromRecitedWords() {
        XCTAssertEqual(MistakeLedger.accuracy(attempted: 0, wrong: 0), 100)
        XCTAssertEqual(MistakeLedger.accuracy(attempted: 20, wrong: 2), 90)
        XCTAssertEqual(MistakeLedger.accuracy(attempted: 3, wrong: 5), 0)
    }
}
