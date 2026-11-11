import XCTest
import Observation
@testable import Quran

final class WordRenderStateTests: XCTestCase {
    /// A fused glyph reveals once all its words are, and is underlined if any is red.
    func testRenderStatesOfAPage() throws {
        let db = Q.database
        var locating = TrackerSnapshot()
        locating.phase = .locating
        let page = db.slot(atFlatIndex: Q.flat(32, 4)).page
        let flats = db.flatIndicesByPage[page] ?? []
        let ids = flats.flatMap { db.slot(atFlatIndex: $0).svgElementIds + db.slot(atFlatIndex: $0).waqfSvgElementIds }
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

    /// Standard (#43): a wrong word is drawn red as soon as it is judged, with the eye off or on; Strict hides it under an underline.
    func testWrongWordIsRedAtOnceInStandard() {
        let db = Q.database
        let flat = Q.flat(32, 4, 3)
        let page = db.slot(atFlatIndex: flat).page
        let id = db.slot(atFlatIndex: flat).svgElementIds[0]
        func state(_ status: WordStatus, _ level: StrictnessLevel, showAll: Bool) -> Int? {
            var s = TrackerSnapshot()
            s.phase = .tracking
            s.bound = Q.flat(32, 3)
            s.strictness = level
            s.statuses = [flat: status]
            return wordRenderStates(page: page, snapshot: s, database: db, showAll: showAll)[id]
        }
        for status in [WordStatus.mistakeLive, .mistakeCommitted] {
            for showAll in [false, true] {
                XCTAssertEqual(state(status, .standard, showAll: showAll), WordRenderState.redUnderlined.rawValue, "standard \(status) eye \(showAll)")
            }
            XCTAssertEqual(state(status, .strict, showAll: false), WordRenderState.underlined.rawValue, "strict stays hidden under an underline")
            XCTAssertEqual(state(status, .strict, showAll: true), WordRenderState.red.rawValue)
        }
    }

    /// A wrong word sharing its glyph with the next, still masked word (a joined waw) stays shown, and still counts as a mistake spot.
    func testWrongWordSharingAGlyphWinsInStandard() throws {
        let db = Q.database
        let fused = try XCTUnwrap(Dictionary(grouping: db.flatWords.indices.filter { !db.slot(atFlatIndex: $0).svgElementIds.isEmpty }) {
            "\(db.slot(atFlatIndex: $0).page) \(db.slot(atFlatIndex: $0).svgElementIds)"
        }.values.first { $0.count == 2 })
        let (a, b) = (fused.min()!, fused.max()!)
        let page = db.slot(atFlatIndex: a).page, glyph = db.slot(atFlatIndex: a).svgElementIds[0]
        for (wrong, other) in [(a, b), (b, a)] {
            var s = TrackerSnapshot()
            s.phase = .tracking
            s.bound = 0
            s.strictness = .standard
            s.statuses = [wrong: .mistakeLive, other: .hidden]
            let state = try XCTUnwrap(wordRenderStates(page: page, snapshot: s, database: db)[glyph])
            XCTAssertEqual(state, WordRenderState.redUnderlined.rawValue)
            XCTAssertTrue(MistakeSpot.isMistake(state))
        }
    }

    /// The tracker's own snapshot carries the level, so the page can tell.
    func testSnapshotCarriesTheLevel() {
        for level in StrictnessLevel.allCases {
            var config = TrackerConfig()
            config.strictness = level
            XCTAssertEqual(RecitationTracker(reference: Q.reference, config: config).snapshot.strictness, level)
        }
    }

    /// 32:3 has a stop mark after word 3. It hides and shows with that word, and never gets its own underline.
    func testStopMarkFollowsItsWord() throws {
        let db = Q.database
        let flat = Q.flat(32, 3, 3)
        let slot = db.slot(atFlatIndex: flat)
        let mark = try XCTUnwrap(slot.waqfSvgElementIds.first)
        func state(_ status: WordStatus) -> Int? {
            var s = TrackerSnapshot()
            s.phase = .tracking
            s.bound = Q.flat(32, 3)
            s.statuses = [flat: status]
            return wordRenderStates(page: slot.page, snapshot: s, database: db)[mark]
        }
        XCTAssertEqual(state(.hidden), WordRenderState.masked.rawValue)
        XCTAssertEqual(state(.pending), WordRenderState.masked.rawValue)
        XCTAssertEqual(state(.mistakeLive), WordRenderState.masked.rawValue, "masked, no underline")
        XCTAssertNil(state(.correct), "visible")
        XCTAssertEqual(state(.correctAfterMistake), WordRenderState.red.rawValue)
    }

    /// Only stop marks: juz stars and sajda marks aren't text being recalled.
    func testOnlyStopMarksAreHidden() throws {
        let db = Q.database
        // Counted once per page + id: words sharing a glyph share its marks. 4272 = the words table's waqf rows.
        let slots = db.wordMaps.flatMap(\.slots)
        let waqf = Set(slots.flatMap { slot in slot.waqfSvgElementIds.map { "\(slot.page) \($0)" } })
        let markers = Set(slots.flatMap { slot in slot.markerSvgElementIds.map { "\(slot.page) \($0)" } })
        XCTAssertEqual(waqf.count, 4272)
        XCTAssertEqual(markers.count, 4272 + 199 + 15, "plus the juz stars and sajda marks, which stay visible")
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

    /// The eye: masked words draw dimmed, red and the current word stay as they are, and the tracker snapshot is untouched.
    func testShowAllOnlyUnmasksAhead() {
        let db = Q.database
        let page = db.slot(atFlatIndex: Q.flat(32, 4)).page
        let flats = db.flatIndicesByPage[page] ?? []
        var s = TrackerSnapshot()
        s.phase = .tracking
        s.bound = flats[0]
        s.currentWord = flats[2]
        s.statuses = [flats[0]: .correctAfterMistake, flats[1]: .correct, flats[2]: .correct, flats[3]: .mistakeLive]
        let before = s
        let hidden = wordRenderStates(page: page, snapshot: s, database: db)
        let shown = wordRenderStates(page: page, snapshot: s, database: db, showAll: true)
        XCTAssertEqual(s, before, "scoring state never changes")
        XCTAssertEqual(Set(hidden.keys), Set(shown.keys))
        XCTAssertTrue(hidden.values.contains(WordRenderState.masked.rawValue))
        XCTAssertFalse(shown.values.contains(WordRenderState.masked.rawValue))
        for (id, state) in hidden {
            let expected = [WordRenderState.masked.rawValue: WordRenderState.ahead.rawValue,
                            WordRenderState.underlined.rawValue: WordRenderState.red.rawValue][state] ?? state
            XCTAssertEqual(shown[id], expected, id)
        }
        XCTAssertEqual(hidden[db.slot(atFlatIndex: flats[3]).svgElementIds[0]], WordRenderState.underlined.rawValue)
        XCTAssertEqual(shown[db.slot(atFlatIndex: flats[3]).svgElementIds[0]], WordRenderState.red.rawValue, "a live mistake is not hidden by the eye")
        XCTAssertEqual(shown[db.slot(atFlatIndex: flats[0]).svgElementIds[0]], WordRenderState.red.rawValue)
    }

    func testEyeRefreshesPageStates() {
        let bar = RecitationBarState()
        var s = TrackerSnapshot()
        s.phase = .locating
        bar.tracking = s
        let page = Q.database.slot(atFlatIndex: Q.flat(32, 4)).page
        XCTAssertEqual(Set(bar.wordStates(page: page)?.values.map { $0 } ?? []), [WordRenderState.masked.rawValue])
        bar.showsWholePage = true
        XCTAssertEqual(Set(bar.wordStates(page: page)?.values.map { $0 } ?? []), [WordRenderState.ahead.rawValue])
    }

    /// A cached page still depends on the eye, so the view is invalidated when it is tapped.
    func testCachedPageStatesDependOnTheEye() {
        let bar = RecitationBarState()
        bar.tracking = TrackerSnapshot()
        let page = Q.database.slot(atFlatIndex: Q.flat(32, 4)).page
        _ = bar.wordStates(page: page)  // fills the cache
        var invalidated = false
        withObservationTracking { _ = bar.wordStates(page: page) } onChange: { invalidated = true }
        bar.showsWholePage = true
        XCTAssertTrue(invalidated)
    }
}
