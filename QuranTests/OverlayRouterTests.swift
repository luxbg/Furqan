import XCTest
@testable import Quran

final class OverlayRouterTests: XCTestCase {
    func testStartsClosed() {
        XCTAssertFalse(OverlayRouter().isOpen)
    }

    func testOpenThenCloseRestoresPage() {
        var r = OverlayRouter()
        r.open(.history)
        XCTAssertEqual(r.current, .history)
        r.close()
        XCTAssertNil(r.current)
    }

    func testCloseFromSessionClosesAll() {
        var r = OverlayRouter()
        r.open(.history)
        r.open(.session(7))
        r.close()
        XCTAssertNil(r.current)
    }

    func testBackFromSessionGoesToHistory() {
        var r = OverlayRouter()
        r.open(.session(7))
        r.back()
        XCTAssertEqual(r.current, .history)
        r.back()
        XCTAssertNil(r.current)
    }

    func testBackWhenClosedStaysClosed() {
        var r = OverlayRouter()
        r.back()
        XCTAssertFalse(r.isOpen)
    }
}
