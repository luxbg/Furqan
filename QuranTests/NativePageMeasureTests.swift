import XCTest
import SwiftUI
@testable import Quran

/// Headless timings for the native page (#129): window resize, a frame of the eye reveal, and stale prefetches. The bounds are loose
/// (a loaded CI Mac); the numbers are printed for the record.
@MainActor
final class NativePageMeasureTests: XCTestCase {
    private func ms(_ n: Int, _ body: () throws -> Void) rethrows -> Double {
        let t = CFAbsoluteTimeGetCurrent()
        for _ in 0..<n { try body() }
        return (CFAbsoluteTimeGetCurrent() - t) * 1000 / Double(n)
    }

    /// A drag-resize asks for a new geometry at every width: one geometry per size, none of it reusable.
    func testResizeGeometryCost() throws {
        let scene = try XCTUnwrap(PageScenes.scene(page: 415)), art = PageScenes.art
        var w = 300.0
        let perSize = ms(100) {
            w += 3
            _ = PageGeometry(scene: scene, art: art, page: 415, opener: false, align: .xMid, size: CGSize(width: w, height: 760), scale: 2)
        }
        print("MEASURE geometry per size: \(String(format: "%.2f", perSize)) ms")
        XCTAssertLessThan(perSize, 8, "a resize frame must not be spent on geometry")
    }

    /// One frame of the reveal (every word of a page animating, blurred) against a still page.
    func testRevealFrameCost() throws {
        let mid = try PageStates.midRecitation(page: 415)
        let scene = try XCTUnwrap(PageScenes.scene(page: 415))
        let plan = WordReveal.plan(old: mid.off, new: mid.on, now: 0, previous: WordReveal(), reduceMotion: false, has: { scene.groups[$0] != nil }, order: { scene.readingOrder(of: $0) })
        func frame(_ reveal: WordReveal, _ now: Double) -> Double {
            let memo = GeometryMemo()
            return ms(5) {
                let r = ImageRenderer(content: PageCanvas(scene: scene, page: 415, states: mid.on, reveal: reveal, now: now, memo: memo).frame(width: 520, height: 760))
                r.scale = 2; _ = r.cgImage
            }
        }
        _ = frame(WordReveal(), 0)  // warm
        let still = frame(WordReveal(), 0), moving = frame(plan, 0.3)
        print("MEASURE page frame still \(String(format: "%.1f", still)) ms, revealing \(String(format: "%.1f", moving)) ms")
        XCTAssertLessThan(moving, max(still * 3, 60), "an animating frame stays within a few frames of a still one")
    }

    /// A cancelled parse that finishes late must not free the slot of the newer parse of the same page.
    func testCancelledParseLeavesNewerInflight() async throws {
        let page = 530
        _ = PageScenes.request(page: page, priority: .background)
        guard let old = PageScenes.inflightID(page: page) else { return }  // already parsed: nothing in flight to test
        PageScenes.cancel(except: [])
        _ = PageScenes.request(page: page, priority: .background)
        XCTAssertFalse(PageScenes.settle(page, id: old, scene: nil), "the old parse is not the slot's owner")
        if let current = PageScenes.inflightID(page: page) { XCTAssertNotEqual(current, old) }
        let scene = await PageScenes.request(page: page).value
        XCTAssertNotNil(scene)
    }

    /// After a rapid jump the parses of pages nobody wants any more are dropped; wanted ones stay.
    func testStalePrefetchIsCancelled() async throws {
        let far = Array(500...520)
        PageScenes.prefetch(far, priority: .background)
        PageScenes.cancel(except: [510])
        XCTAssertTrue(PageScenes.inflightPages.isDisjoint(with: Set(far).subtracting([510])), "stale parses dropped")
        let again = await PageScenes.request(page: 505).value, kept = await PageScenes.request(page: 510).value
        XCTAssertNotNil(again, "a page asked for again after a cancel still parses")
        XCTAssertNotNil(kept, "a kept page finishes")
    }
}
