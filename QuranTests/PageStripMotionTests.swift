import XCTest
@testable import Quran

/// The strip keeps to the page (#205): it is placed from the page's own offset, so it moves under a finger and on the same
/// spring after it, and what is lit follows.
final class PageStripSyncTests: XCTestCase {
    private func position(_ right: Int, _ step: Int, _ offset: CGFloat) -> CGFloat {
        PageStripSync.position(rightPage: right, step: step, dragOffset: offset, width: 700)
    }

    func testFollowsTheDrag() {
        for step in [1, 2] {
            XCTAssertEqual(position(505, step, 0), 505)
            XCTAssertEqual(position(505, step, 350), 505 + CGFloat(step) / 2, "half a width is half a step")
            XCTAssertEqual(position(505, step, 700), CGFloat(505 + step))
            XCTAssertEqual(position(505, step, -700), CGFloat(505 - step), "dragged the other way")
        }
    }

    /// A commit swaps the page and carries the offset a width back: the strip must not jump at the swap.
    func testSwapDoesNotMoveIt() {
        for step in [1, 2] {
            for offset in [0, 120, 300, 699] as [CGFloat] {
                XCTAssertEqual(position(505 + step, step, offset - 700), position(505, step, offset), accuracy: 1e-9, "forward, step \(step)")
                XCTAssertEqual(position(505 - step, step, offset + 700), position(505, step, offset), accuracy: 1e-9, "back, step \(step)")
            }
        }
    }

    func testLitAndMiddleFollowIt() {
        XCTAssertEqual(PageStripSync.lit(position: 505, step: 1), [505])
        XCTAssertEqual(PageStripSync.lit(position: 505.4, step: 1), [505])
        XCTAssertEqual(PageStripSync.lit(position: 505.6, step: 1), [506])
        XCTAssertEqual(PageStripSync.lit(position: 501, step: 2), [501, 502])
        XCTAssertEqual(PageStripSync.lit(position: 501.9, step: 2), [501, 502])
        XCTAssertEqual(PageStripSync.lit(position: 502.1, step: 2), [503, 504])
        XCTAssertEqual(PageStripSync.lit(position: 1, step: 2), [1, 2])
        XCTAssertEqual(PageStripSync.lit(position: 604, step: 1), [604])
        XCTAssertEqual(PageStripSync.nearest(centre: 0), 1)
        XCTAssertEqual(PageStripSync.nearest(centre: 700), 604)
    }

    func testBrowsingStaysOnTheBook() {
        XCTAssertEqual(PageStripSync.clamped(browse: -900, position: 505), -504)
        XCTAssertEqual(PageStripSync.clamped(browse: 900, position: 505), 99)
        XCTAssertEqual(PageStripSync.clamped(browse: 3, position: 505), 3)
    }
}
