import XCTest
@testable import Quran

/// "I said it right" on the reading page (#66): marked red words draw green, the rest is untouched, and it is only offered for a saved session.
@MainActor
final class MarkCorrectPageTests: XCTestCase {
    private let db = QuranDatabase()

    private func snapshot(red: [Int]) -> TrackerSnapshot {
        var s = TrackerSnapshot()
        for f in red { s.statuses[f] = .mistakeCommitted }
        return s
    }

    func testMarkedRedWordDrawsGreenAndOthersStay() {
        let flats = db.flatIndicesByPage[3]!
        let a = flats[3], b = flats[5]
        let snap = snapshot(red: [a, b])
        let plain = wordRenderStates(page: 3, snapshot: snap, database: db)
        let marked = wordRenderStates(page: 3, snapshot: snap, database: db, markedCorrect: [a])
        let idsA = Set(db.slot(atFlatIndex: a).svgElementIds)
        XCTAssertTrue(idsA.allSatisfy { plain[$0] == WordRenderState.underlined.rawValue })
        XCTAssertTrue(idsA.allSatisfy { marked[$0] == WordRenderState.fixed.rawValue })
        XCTAssertTrue(MistakeSpot.isMistake(WordRenderState.fixed.rawValue), "a marked word keeps a VoiceOver stop, with Undo in its popover")
        for id in db.slot(atFlatIndex: b).svgElementIds where !idsA.contains(id) { XCTAssertEqual(marked[id], plain[id]) }   // the other red word is unchanged
        XCTAssertEqual(wordRenderStates(page: 3, snapshot: snap, database: db, markedCorrect: [flats[0]]), plain)           // a word that is not red cannot turn green
    }

    func testEyeShowsMarkedWordGreenToo() {
        let a = db.flatIndicesByPage[3]![3]
        let states = wordRenderStates(page: 3, snapshot: snapshot(red: [a]), database: db, showAll: true, markedCorrect: [a])
        XCTAssertTrue(db.slot(atFlatIndex: a).svgElementIds.allSatisfy { states[$0] == WordRenderState.fixed.rawValue })
    }

    func testReviewSessionOnlyUntilTheNextRecording() {
        let bar = RecitationBarState()
        XCTAssertNil(bar.reviewSession)
        bar.reviewSession = 4; bar.markedCorrect = [7]
        bar.startRecording()
        XCTAssertNil(bar.reviewSession)          // not available during recitation
        XCTAssertTrue(bar.markedCorrect.isEmpty)
    }

    func testRedWordsAreTappableWhileRecordingAndAfterSaveOnly() {
        let bar = RecitationBarState()
        XCTAssertFalse(bar.mistakesReachable)          // before any session: a click toggles the bar
        bar.startRecording()
        XCTAssertTrue(bar.mistakesReachable)
        bar.reviewSession = 4
        bar.isRecording = false
        XCTAssertTrue(bar.mistakesReachable)           // after Done: the click layer forwards to the red word
        bar.startRecording(); bar.isRecording = false
        XCTAssertFalse(bar.mistakesReachable)          // a new session clears it
    }

    func testPopoverCardOffersTheActionsOnlyWhenGiven() {
        var snap = TrackerSnapshot(); let f = db.flatIndicesByPage[3]![3]; snap.statuses[f] = .mistakeCommitted
        let info = MistakeInfo(flat: f, snapshot: snap, database: db)
        XCTAssertNotNil(info)
        XCTAssertNil(MistakeCard(info: info!).actions)
        var got: [Bool] = []
        let actions = MistakeActions(marked: false, set: { got.append($0) }, hear: nil)
        MistakeCard(info: info!, actions: actions).actions?.set(true)
        MistakeCard(info: info!, actions: actions).actions?.set(false)
        XCTAssertEqual(got, [true, false])
    }
}
