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

/// The reveal plan, the native twin of `setWordStates` in the page script.
final class WordRevealTests: XCTestCase {
    func plan(_ old: [String: Int], _ new: [String: Int], now: Double = 10, previous: WordReveal = WordReveal(), still: Bool = false) -> WordReveal {
        // words "a0"... sit on rows of 3; x falls as the index rises (right to left)
        WordReveal.plan(old: old, new: new, now: now, previous: previous, reduceMotion: still, has: { _ in true },
                        order: { id in let n = Int(id.dropFirst()) ?? 0; return (n / 3, Double(100 - n)) })
    }

    func testHiddenWordsFadeInInReadingOrderWithTheSharedStagger() {
        let new = Dictionary(uniqueKeysWithValues: (0..<6).map { ("a\($0)", 0) })
        let p = plan(Dictionary(uniqueKeysWithValues: (0..<6).map { ("a\($0)", 1) }), new)
        XCTAssertEqual(p.items.count, 6)
        for i in 0..<6 { XCTAssertEqual(p.items["a\(i)"]?.delay ?? -1, RevealTiming.delay(index: i, count: 6), accuracy: 1e-9) }
        XCTAssertEqual(p.items["a0"]?.kind, .fadeIn)
        XCTAssertEqual(p.items["a0"]?.o0, 0); XCTAssertEqual(p.items["a0"]?.k0, 8)
    }

    func testGoldSettlesAndEyeOffFadesOut() {
        XCTAssertEqual(plan(["a": 5], ["a": 0]).items["a"]?.kind, .settle)
        XCTAssertEqual(plan(["a": 6], ["a": 1]).items["a"]?.kind, .fadeOut)
        XCTAssertTrue(plan(["a": 0], ["a": 1]).isEmpty, "a word going hidden with no eye is instant")
        XCTAssertTrue(plan(["a": 1], ["a": 3]).isEmpty, "a live mistake just gets its underline")
    }

    func testReduceMotionAnimatesNothing() {
        XCTAssertTrue(plan(["a": 1], ["a": 0], still: true).isEmpty)
    }

    func testVisualRunsFromHiddenBlurredToSharpAndEnds() throws {
        let p = plan(["a": 1], ["a": 0])
        let start = try XCTUnwrap(p.visual(of: "a", at: 10)), mid = try XCTUnwrap(p.visual(of: "a", at: 10 + RevealTiming.duration / 2))
        XCTAssertEqual(start.opacity, 0, accuracy: 1e-9); XCTAssertEqual(start.blur, 8)
        XCTAssertEqual(mid.opacity, 0.5, accuracy: 1e-9)  // smoothstep is 0.5 at the half
        XCTAssertNil(p.visual(of: "a", at: 10 + RevealTiming.duration + 0.001))
        XCTAssertNil(p.visual(of: "b", at: 10))
    }

    func testChangeOfMindContinuesFromWhereTheWordIs() throws {
        let first = plan(["a": 1], ["a": 6])
        let t = 10 + RevealTiming.duration / 2
        let seen = try XCTUnwrap(first.visual(of: "a", at: t))
        let back = plan(["a": 6], ["a": 1], now: t, previous: first)
        XCTAssertEqual(back.items["a"]?.kind, .fadeOut)
        XCTAssertEqual(try XCTUnwrap(back.items["a"]).o0, seen.opacity, accuracy: 1e-9)
        XCTAssertEqual(back.items["a"]?.k0, seen.blur)
    }

    func testUnchangedWordsKeepAnimatingAndFinishedOnesAreDropped() {
        let first = plan(["a": 1, "b": 1], ["a": 0, "b": 0])
        let later = plan(["a": 0, "b": 0, "c": 1], ["a": 0, "b": 0, "c": 0], now: 10.1, previous: first)
        XCTAssertNotNil(later.items["a"]); XCTAssertNotNil(later.items["c"])
        let muchLater = plan([:], [:], now: 20, previous: first)
        XCTAssertTrue(muchLater.isEmpty)
    }
}
