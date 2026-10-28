import XCTest
@testable import Quran

final class MistakeLedgerTests: XCTestCase {
    func testAccuracy() {
        XCTAssertEqual(MistakeLedger.accuracy(attempted: 0, wrong: 0), 100)
        XCTAssertEqual(MistakeLedger.accuracy(attempted: 20, wrong: 2), 90)
        XCTAssertEqual(MistakeLedger.accuracy(attempted: 3, wrong: 5), 0)
    }
}
