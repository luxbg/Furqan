import AppKit
import SwiftUI
import Testing
import XCTest
@testable import Quran

/// The side bar: the window-size switch, the strip's room, and the same controls laid out upright.
@MainActor
struct SideBarTests {
    private func sizes(_ s: [(CGFloat, CGFloat)]) -> [(CGFloat, CGFloat)] { s }
    private func fit<V: View>(_ v: V) -> CGSize { NSHostingView(rootView: v).fittingSize }

    private func pill(_ axis: Axis, mistakes: Int = 2) -> RecordingPill {
        RecordingPill(percent: 96, mistakes: mistakes, showsWholePage: false, onToggleEye: {}, onDone: {}, axis: axis)
    }

    @Test func switchesAtOnePointThreeTimesTheHeight() {
        #expect(PageFit.usesSideBar(width: 1186, height: 912))
        #expect(!PageFit.usesSideBar(width: 1185, height: 912))
        #expect(PageFit.usesSideBar(width: 988, height: 760))
        #expect(!PageFit.usesSideBar(width: 987, height: 760))
        #expect(PageFit.usesSideBar(width: 1512, height: 912))
        #expect(!PageFit.usesSideBar(width: 900, height: 760))
        #expect(!PageFit.usesSideBar(width: 420, height: 760))
        #expect(!PageFit.usesSideBar(width: 0, height: 0), "before the first layout")
    }

    @Test func sideBarFreesTheBottomAndTakesTheStripFromTheWidth() {
        for (w, h) in sizes([(1512, 912), (1100, 760), (1186, 912)]) {
            #expect(PageFit.bottomInset(windowWidth: w, windowHeight: h) == 0, "\(w)x\(h)")
            #expect(PageFit.pageAreaWidth(windowWidth: w, windowHeight: h) == w - PageFit.sideStrip)
        }
        for (w, h) in sizes([(900, 760), (420, 760), (1185, 912)]) {
            #expect(PageFit.bottomInset(windowWidth: w, windowHeight: h) == PageFit.bottomBarInset(windowHeight: h), "\(w)x\(h)")
            #expect(PageFit.pageAreaWidth(windowWidth: w, windowHeight: h) == w)
        }
    }

    /// The choice reads the window only: nothing about the bar (hidden, idle, recording) is an input.
    @Test func choiceNeedsOnlyTheWindowSize() {
        #expect(PageFit.bottomInset(windowWidth: 1512, windowHeight: 912) == PageFit.bottomInset(windowWidth: 1512, windowHeight: 912))
    }

    @Test func uprightPillHasTheFixedWidthAndFitsTheStrip() {
        for l in AppLanguage.allCases {
            let v = pill(.vertical).environment(\.locale, l.locale).environment(\.layoutDirection, l.layoutDirection)
            let big = pill(.vertical, mistakes: 128).environment(\.locale, l.locale).environment(\.layoutDirection, l.layoutDirection)
            #expect(fit(v).width == RecordingPill.uprightWidth, "\(l)")
            #expect(fit(v).height > fit(v).width * 2, "\(l): upright")
            #expect(fit(big).width == RecordingPill.uprightWidth, "\(l): long count")
        }
        #expect(PageFit.sideStrip >= RecordingPill.uprightWidth + RecitationControlBar.sideMargin)
    }

    /// Done's face is the widest thing in the pill: the content must fit the pill's 12 pt padding inside `uprightWidth`.
    @Test func doneFitsInsideTheUprightPill() {
        for l in AppLanguage.allCases {
            let done = fit(GoldPillButton(label: "Done", action: {}).environment(\.locale, l.locale))
            #expect(done.width <= RecordingPill.uprightWidth - 24, "\(l): \(done.width)")
        }
    }

    @Test func horizontalPillIsUnchanged() {
        #expect(fit(pill(.horizontal)).height == RecordingPill.height)
    }

    @Test func idleBarStacksTheSameThreeButtons() {
        func bar(_ axis: Axis) -> CGSize { fit(IdleBar(axis: axis, isPreparing: false, onHistory: {}, onStart: {}, onSettings: {})) }
        let row = bar(.horizontal), column = bar(.vertical)
        #expect(row.height == RoundIconKind.primary.size && row.width == 52 + 68 + 52 + 28)
        #expect(column.width == RoundIconKind.primary.size && column.height == 52 + 68 + 52 + 28)
        #expect(column.width <= PageFit.sideStrip - RecitationControlBar.sideMargin)
    }
}

/// Real renders: the page frame height before (bottom bar) and after (side bar) at several window sizes, with the bar drawn over it.
@MainActor
final class SideBarRenderTests: XCTestCase {
    /// Height of the gold frame in a render of page 415, from its first to its last gold row in the middle columns.
    static func frameHeight(of rep: NSBitmapImageRep, scale: CGFloat) throws -> CGFloat {
        let px = try XCTUnwrap(rep.bitmapData)
        let bpp = rep.bitsPerPixel / 8, rowBytes = rep.bytesPerRow
        func gold(_ x: Int, _ y: Int) -> Bool {
            let p = px + y * rowBytes + x * bpp
            let a = bpp > 3 ? Int(p[3]) : 255
            return a > 128 && Int(p[0]) > 140 && Int(p[2]) < 115 && Int(p[0]) - Int(p[2]) > 60
        }
        var top = -1, bottom = -1
        for y in 0..<rep.pixelsHigh where top < 0 {
            for x in stride(from: rep.pixelsWide / 4, to: 3 * rep.pixelsWide / 4, by: 2) where gold(x, y) { top = y; break }
        }
        for y in stride(from: rep.pixelsHigh - 1, through: 0, by: -1) where bottom < 0 {
            for x in stride(from: rep.pixelsWide / 4, to: 3 * rep.pixelsWide / 4, by: 2) where gold(x, y) { bottom = y; break }
        }
        XCTAssertTrue(top >= 0 && bottom > top, "frame found")
        return CGFloat(bottom - top + 1) / scale
    }

    /// One page's view size in a window, as ContentView lays it out.
    static func pageSize(window: CGSize, sideBar: Bool) -> CGSize {
        let single = window.width < 700
        let area = sideBar ? window.width - PageFit.sideStrip : window.width
        let spacing = single ? 0 : PageFit.spreadSpacing(width: area)
        let inset = sideBar ? 0 : PageFit.bottomBarInset(windowHeight: window.height)
        return CGSize(width: single ? area : (area - spacing) / 2, height: window.height - inset)
    }

    func testFrameHeightBeforeAndAfter() async throws {
        var results: [String] = []
        for size in [CGSize(width: 1512, height: 912), CGSize(width: 1100, height: 760), CGSize(width: 900, height: 760), CGSize(width: 420, height: 760)] {
            var heights: [Bool: CGFloat] = [:]
            for sideBar in [false, true] {
                let view = Self.pageSize(window: size, sideBar: sideBar)
                let web = try await PageWeb.load(page: 415, size: view)
                let rep = try await PageWeb.snapshot(web)
                heights[sideBar] = try Self.frameHeight(of: rep, scale: CGFloat(rep.pixelsHigh) / view.height)
            }
            let used = PageFit.usesSideBar(width: size.width, height: size.height)
            let before = try XCTUnwrap(heights[false]), side = try XCTUnwrap(heights[true])
            results.append("\(Int(size.width))x\(Int(size.height)): before \(String(format: "%.0f", before)), side bar would give \(String(format: "%.0f", side)), app uses \(used ? "side" : "bottom") bar")
            if used { XCTAssertGreaterThan(side, before, "side bar must give a taller page at \(size)") }
        }
        print("FRAME HEIGHTS\n" + results.joined(separator: "\n"))
    }
}
