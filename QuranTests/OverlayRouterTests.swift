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

    func testBackFromSessionOpenedInHistoryGoesToHistory() {
        var r = OverlayRouter()
        r.open(.history)
        r.open(.session(7))
        r.back()
        XCTAssertEqual(r.current, .history)
        r.back()
        XCTAssertNil(r.current)
    }

    /// After Done's link opens the session over the page: Back returns to the page, not to History.
    func testBackFromSessionOpenedFromPageGoesToPage() {
        var r = OverlayRouter()
        r.open(.session(7))
        XCTAssertFalse(r.sessionOpenedFromHistory)
        r.back()
        XCTAssertNil(r.current)
        r.open(.history)
        r.open(.session(7))
        XCTAssertTrue(r.sessionOpenedFromHistory)
        r.close()
        r.open(.session(8))
        XCTAssertFalse(r.sessionOpenedFromHistory)
    }

    func testBackWhenClosedStaysClosed() {
        var r = OverlayRouter()
        r.back()
        XCTAssertFalse(r.isOpen)
    }

    private let esc = OverlayRouter.escapeKeyCode

    func testEscapeStepsBackAndIsConsumed() {
        var r = OverlayRouter()
        r.open(.history)
        r.open(.session(Overlay.placeholderSessionID))
        XCTAssertEqual(r.route(keyCode: esc, inOurWindow: true), .consumed)
        XCTAssertEqual(r.current, .history)
        XCTAssertEqual(r.route(keyCode: esc, inOurWindow: true), .consumed)
        XCTAssertFalse(r.isOpen)
    }

    func testNoOverlayLeavesKeysToThePage() {
        var r = OverlayRouter()
        XCTAssertEqual(r.route(keyCode: esc, inOurWindow: true), .page)
        XCTAssertEqual(r.route(keyCode: 123, inOurWindow: true), .page)
    }

    /// Arrow keys while open never reach the page and leave the overlay alone.
    func testOtherKeysPassThroughWhileOpen() {
        var r = OverlayRouter()
        r.open(.history)
        XCTAssertEqual(r.route(keyCode: 123, inOurWindow: true), .passThrough)
        XCTAssertEqual(r.current, .history)
    }

    /// A key from another window (or before our window is known) is never touched.
    func testOtherWindowFailsClosed() {
        var r = OverlayRouter()
        r.open(.history)
        XCTAssertEqual(r.route(keyCode: esc, inOurWindow: false), .passThrough)
        XCTAssertEqual(r.current, .history)
        var closed = OverlayRouter()
        XCTAssertEqual(closed.route(keyCode: 123, inOurWindow: false), .passThrough)
    }

    func testLaunchValues() {
        XCTAssertEqual(Overlay(launchValue: "history"), .history)
        XCTAssertEqual(Overlay(launchValue: "session"), .session(Overlay.placeholderSessionID))
        XCTAssertEqual(Overlay(launchValue: "session:3"), .session(3))
        XCTAssertNil(Overlay(launchValue: nil))
        XCTAssertNil(Overlay(launchValue: "nope"))
    }

    func testBarShownOnPageWhateverTheState() {
        let r = OverlayRouter()
        XCTAssertTrue(r.showsBar(isRecording: false, isPreparing: false))
        XCTAssertTrue(r.showsBar(isRecording: true, isPreparing: false))
    }

    /// Idle bar over an overlay is hidden; a running or starting session keeps it for Stop.
    func testBarOverOverlayOnlyWhileSessionRuns() {
        var r = OverlayRouter()
        r.open(.history)
        XCTAssertFalse(r.showsBar(isRecording: false, isPreparing: false))
        XCTAssertTrue(r.showsBar(isRecording: true, isPreparing: false))
        XCTAssertTrue(r.showsBar(isRecording: false, isPreparing: true))
        r.open(.session(7))
        XCTAssertFalse(r.showsBar(isRecording: false, isPreparing: false))
    }

    func testToggleHistoryOpensThenCloses() {
        var r = OverlayRouter()
        r.toggleHistory()
        XCTAssertEqual(r.current, .history)
        r.toggleHistory()
        XCTAssertNil(r.current)
    }

    /// From a Session, Cmd+Y goes to History rather than closing everything.
    func testToggleHistoryFromSessionShowsHistory() {
        var r = OverlayRouter()
        r.open(.session(3))
        r.toggleHistory()
        XCTAssertEqual(r.current, .history)
    }
}
