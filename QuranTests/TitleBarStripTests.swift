#if os(macOS)
import XCTest
import SwiftUI
@testable import Quran

/// The main window has no title bar: its strip beside the traffic lights is a top safe area over the stage.
@MainActor
final class TitleBarStripTests: XCTestCase {
    /// Red and green at `y` (from the top) of a 200 x 120 stage under a 28 pt top safe area: white paper, green pages.
    private func pixel(y: Int, brightness: Double) throws -> (r: CGFloat, g: CGFloat) {
        let stage = Color(.sRGB, red: 0, green: 1, blue: 0)
            .mushafStage(background: .white, brightness: brightness, overlay: { EmptyView() }, bar: { EmptyView() })
            .safeAreaInset(edge: .top, spacing: 0) { Color.clear.frame(height: 28) }
        let host = NSHostingView(rootView: stage.frame(width: 200, height: 120))
        host.frame = NSRect(x: 0, y: 0, width: 200, height: 120)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        let scale = rep.pixelsHigh / 120
        let c = try XCTUnwrap(rep.colorAt(x: 100 * scale, y: y * scale)?.usingColorSpace(.sRGB))
        return (c.redComponent, c.greenComponent)
    }

    func testPageColourFillsTheStripAndThePagesStayBelowIt() throws {
        XCTAssertGreaterThan(try pixel(y: 14, brightness: 1).r, 0.9, "paper in the strip")
        XCTAssertLessThan(try pixel(y: 60, brightness: 1).r, 0.4, "pages below it")
    }

    func testBrightnessDimsTheStripToo() throws {
        let strip = try pixel(y: 14, brightness: 0.5), pages = try pixel(y: 60, brightness: 0.5)
        XCTAssertEqual(strip.r, 0.5, accuracy: 0.1)
        XCTAssertEqual(pages.g, 0.5, accuracy: 0.1)
    }
}
#endif
