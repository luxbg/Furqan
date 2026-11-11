import XCTest
@testable import Quran

final class HistoryShellTests: XCTestCase {
    func testNoStoreOrEmptyStoreMeansNoSessions() throws {
        XCTAssertFalse(HistoryShell.hasSessions(in: nil))
        XCTAssertFalse(HistoryShell.hasSessions(in: try SessionStore(path: ":memory:")))
    }

    func testSavedSessionMeansSessions() throws {
        let store = try SessionStore(path: ":memory:")
        try store.save(SessionRecord(date: Date(), firstFlat: 1, lastFlat: 2, firstPage: 1, lastPage: 1, accuracy: 1, durationSeconds: 5))
        XCTAssertTrue(HistoryShell.hasSessions(in: store))
    }

    func testFirstSessionSavingShowsTheListNotTheEmptyState() {
        let pending = PendingSession(date: Date(), firstFlat: 1, lastFlat: 2)
        XCTAssertFalse(HistoryShell.showsList(hasSessions: false, pending: nil))
        XCTAssertTrue(HistoryShell.showsList(hasSessions: false, pending: pending))
        XCTAssertTrue(HistoryShell.showsList(hasSessions: true, pending: nil))
    }

    func testCmdYOpensAndEscCloses() {
        var r = OverlayRouter()
        r.toggleHistory()
        XCTAssertEqual(r.current, .history)
        XCTAssertEqual(r.route(keyCode: OverlayRouter.escapeKeyCode, inOurWindow: true), .consumed)
        XCTAssertFalse(r.isOpen)
    }

    func testBarHiddenOverHistoryWhenIdle() {
        var r = OverlayRouter()
        r.open(.history)
        XCTAssertFalse(r.showsBar(isRecording: false, isPreparing: false))
    }
}
