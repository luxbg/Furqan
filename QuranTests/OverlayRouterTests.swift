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

    /// Esc steps back one level: Session to History, History to the page.
    func testEscapeFromSessionThenHistory() {
        var r = OverlayRouter()
        r.open(.history)
        r.open(.session(Overlay.placeholderSessionID))
        r.back()
        XCTAssertEqual(r.current, .history)
        r.back()
        XCTAssertFalse(r.isOpen)
    }

    /// The router is the only state an overlay owns: reopening after close gives a fresh History, nothing is carried over.
    func testReopenAfterCloseStartsClean() {
        var r = OverlayRouter()
        r.open(.session(7))
        r.close()
        XCTAssertEqual(r, OverlayRouter())
        r.open(.history)
        XCTAssertEqual(r.current, .history)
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
