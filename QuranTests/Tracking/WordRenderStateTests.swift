import XCTest
@testable import Quran

final class WordRenderStateTests: XCTestCase {
    /// A fused glyph reveals once all its words are, and is underlined if any is red.
    func testRenderStatesOfAPage() throws {
        let db = Q.database
        var locating = TrackerSnapshot()
        locating.phase = .locating
        let page = db.slot(atFlatIndex: Q.flat(32, 4)).page
        let flats = db.flatIndicesByPage[page] ?? []
        let ids = flats.flatMap { db.slot(atFlatIndex: $0).svgElementIds }
        let masked = wordRenderStates(page: page, snapshot: locating, database: db)
        XCTAssertEqual(Set(masked.keys), Set(ids))
        XCTAssertTrue(masked.values.allSatisfy { $0 == WordRenderState.masked.rawValue })

        // Glyph ids are unique per page only.
        let fused = try XCTUnwrap(Dictionary(grouping: db.flatWords.indices.filter { !db.slot(atFlatIndex: $0).svgElementIds.isEmpty }) {
            "\(db.slot(atFlatIndex: $0).page) \(db.slot(atFlatIndex: $0).svgElementIds)"
        }.values.first { $0.count == 2 })
        let (a, b) = (fused.min()!, fused.max()!)
        let onPage = db.slot(atFlatIndex: a).page
        let glyph = db.slot(atFlatIndex: a).svgElementIds[0]
        func state(_ statuses: [Int: WordStatus]) -> Int? {
            var s = TrackerSnapshot()
            s.phase = .tracking
            s.bound = 0
            s.statuses = statuses
            return wordRenderStates(page: onPage, snapshot: s, database: db)[glyph]
        }
        XCTAssertEqual(state([a: .correct]), WordRenderState.masked.rawValue, "one word left")
        XCTAssertNil(state([a: .correct, b: .correct]), "visible once both are revealed")
        XCTAssertEqual(state([a: .correct, b: .mistakeLive]), WordRenderState.underlined.rawValue)
        XCTAssertEqual(state([a: .correctAfterMistake, b: .correct]), WordRenderState.red.rawValue)
    }

    func testFinishedPageIsVisibleExceptRed() {
        let db = Q.database
        var s = TrackerSnapshot()
        s.phase = .finished
        s.bound = Q.flat(32, 4)
        let flat = Q.flat(32, 4, 2)
        s.statuses = [flat: .correctAfterMistake]
        let states = wordRenderStates(page: db.slot(atFlatIndex: flat).page, snapshot: s, database: db)
        XCTAssertEqual(states[db.slot(atFlatIndex: flat).svgElementIds[0]], WordRenderState.red.rawValue)
        XCTAssertEqual(states.count, db.slot(atFlatIndex: flat).svgElementIds.count)
    }
}
