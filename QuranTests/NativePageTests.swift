import XCTest
import SwiftUI
@testable import Quran

/// The native page's parts that do not need a picture: the scene parser, the geometry rules, word-state colours.
final class NativePageTests: XCTestCase {
    func geometry(_ page: Int, align: PageGeometry.Align = .xMid, size: CGSize = CGSize(width: 520, height: 760)) throws -> PageGeometry {
        PageGeometry(scene: try XCTUnwrap(PageScenes.scene(page: page)), art: PageScenes.art, page: page, opener: page <= 2, align: align, size: size)
    }

    func testTransformListAppliesRightToLeft() {
        let scene = SVGScene(data: Data(#"<svg viewBox="0 0 10 10"><g id="a" transform="translate(5 0) scale(2)"><path d="M 1 1 L 2 1 L 2 2 z"/></g></svg>"#.utf8))
        let box = scene?.bbox(of: "a", adjust: { scene!.ops[$0].ctm })  // group space: the transform of "a" is removed again
        XCTAssertEqual(box?.minX ?? 0, 1, accuracy: 1e-9)
        let page = scene.map { $0.ops[0].path.boundingBoxOfPath.applying($0.ops[0].ctm) }
        XCTAssertEqual(page?.minX ?? 0, 7, accuracy: 1e-9)  // scale first, then move: 1 * 2 + 5
    }

    func testPageSceneHasLinesWordsAndRegions() throws {
        let s = try XCTUnwrap(PageScenes.scene(page: 415))
        XCTAssertEqual(s.lines.count, 15)
        XCTAssertNotNil(s.groups["md-page-inner"])
        XCTAssertNotNil(s.groups["md-non-quranic-header-surah-name"])
        XCTAssertTrue(s.ops.contains { $0.word?.hasPrefix("md-word-") == true })
        XCTAssertNotNil(PageScenes.art?.groups["pf-frame"])
    }

    func testBoxIsTheExactPathBoundsNotTheControlPoints() throws {
        // md-word-028 on page 415: the web view's getBBox says 249.8865, 185.4031, 23.2536 x 23.8260
        let s = try XCTUnwrap(PageScenes.scene(page: 415))
        let b = try XCTUnwrap(s.bbox(of: "md-word-028"))
        XCTAssertEqual(b.minX, 249.8865, accuracy: 0.001)
        XCTAssertEqual(b.width, 23.2536, accuracy: 0.001)
    }

    func testRegularPageHasHeadersFooterAndFrame() throws {
        let g = try geometry(415)
        XCTAssertNotNil(g.surah); XCTAssertNotNil(g.juz); XCTAssertNotNil(g.footer); XCTAssertNotNil(g.frame)
        XCTAssertEqual(g.footer?.box.size, CGSize(width: 22, height: 12))
        XCTAssertEqual(g.surah?.box.height, 26)  // the 1.3x header art
        XCTAssertNil(g.openerNumber)
        XCTAssertEqual(g.content?.box.minY, 22)
        XCTAssertEqual(g.footer?.box.maxY, 758)  // 12 tall in a 14 row whose bottom 2 are padding
    }

    func testOpenerPagesHaveNoHeaderAndAnArabicIndicNumber() throws {
        for (page, digit, leading) in [(1, "١", false), (2, "٢", true)] {
            let g = try geometry(page)
            XCTAssertNil(g.surah); XCTAssertNil(g.juz); XCTAssertNil(g.footer); XCTAssertNil(g.frame)
            XCTAssertEqual(g.openerNumber?.text, digit)
            XCTAssertEqual(g.openerNumber?.leading, leading)
            XCTAssertEqual(try XCTUnwrap(g.content).box.minY, 25 + 0.2 * 710, accuracy: 1)  // pushed down a fifth of the row
        }
    }

    func testHizbMarkerOnlyWhereThePageHasOneAndRoomForIt() throws {
        XCTAssertNotNil(try geometry(17).hizb)       // page 17 has a marker
        XCTAssertNil(try geometry(50).hizb)          // page 50 has none
        XCTAssertNil(try geometry(17, size: CGSize(width: 330, height: 760)).hizb)  // no margin left to hold it
    }

    func testTextAlignPinsTheTextToTheInnerEdge() throws {
        let lead = try XCTUnwrap(try geometry(415, align: .xMin, size: CGSize(width: 700, height: 760)).content)
        let trail = try XCTUnwrap(try geometry(415, align: .xMax, size: CGSize(width: 700, height: 760)).content)
        XCTAssertEqual(lead.alignX, 0); XCTAssertEqual(trail.alignX, 1)
        XCTAssertLessThan(lead.transform.tx, trail.transform.tx)
    }

    func testWordStateColoursAndMasking() {
        XCTAssertNil(PageRenderer.stateColor(0))
        XCTAssertNotNil(PageRenderer.stateColor(2)); XCTAssertNotNil(PageRenderer.stateColor(4))
        XCTAssertNotNil(PageRenderer.stateColor(5)); XCTAssertNotNil(PageRenderer.stateColor(6))
        XCTAssertTrue(PageRenderer.isHidden(1)); XCTAssertTrue(PageRenderer.isHidden(3))
        for s in [0, 2, 4, 5, 6] { XCTAssertFalse(PageRenderer.isHidden(s)) }
    }
}
