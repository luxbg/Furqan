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

    func testEscapeStepsBackAndIsConsumed() {
        var r = OverlayRouter()
        r.open(.session(Overlay.placeholderSessionID))
        XCTAssertTrue(r.handleKey(OverlayRouter.escapeKeyCode))
        XCTAssertEqual(r.current, .history)
        XCTAssertTrue(r.handleKey(OverlayRouter.escapeKeyCode))
        XCTAssertFalse(r.isOpen)
    }

    func testEscapeWithNoOverlayPassesThrough() {
        var r = OverlayRouter()
        XCTAssertFalse(r.handleKey(OverlayRouter.escapeKeyCode))
    }

    /// Arrow keys while open are not consumed here and never turn the page (ContentView returns early).
    func testOtherKeysLeaveOverlayAlone() {
        var r = OverlayRouter()
        r.open(.history)
        XCTAssertFalse(r.handleKey(123))
        XCTAssertEqual(r.current, .history)
    }
}
