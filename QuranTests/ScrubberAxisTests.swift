import XCTest
@testable import Quran

/// The playback scrubber runs from the right in Arabic: positions mirror, and a click maps back to the same time.
final class ScrubberAxisTests: XCTestCase {
    func testLeftToRightIsPlain() {
        XCTAssertEqual(ScrubberAxis.x(fraction: 0.25, width: 400, rtl: false), 100)
        XCTAssertEqual(ScrubberAxis.fraction(x: 100, width: 400, rtl: false), 0.25)
    }

    func testRightToLeftMirrors() {
        XCTAssertEqual(ScrubberAxis.x(fraction: 0, width: 400, rtl: true), 400, "the start is at the right")
        XCTAssertEqual(ScrubberAxis.x(fraction: 0.25, width: 400, rtl: true), 300)
        XCTAssertEqual(ScrubberAxis.fraction(x: 300, width: 400, rtl: true), 0.25)
        XCTAssertEqual(ScrubberAxis.fraction(x: -20, width: 400, rtl: true), 1, "a drag past the left end clamps to the end")
        XCTAssertEqual(ScrubberAxis.fraction(x: 999, width: 400, rtl: true), 0)
    }

    func testRoundTrip() {
        for rtl in [false, true] { for f in stride(from: 0.0, through: 1.0, by: 0.1) {
            XCTAssertEqual(ScrubberAxis.fraction(x: ScrubberAxis.x(fraction: f, width: 321, rtl: rtl), width: 321, rtl: rtl), f, accuracy: 1e-9)
        } }
    }
}
