import AppKit
import SwiftUI
import Testing
import XCTest
@testable import Quran

/// The side bar: the window-size switch, the room it needs, and the same controls laid out upright.
@MainActor
struct SideBarTests {
    private func fit<V: View>(_ v: V) -> CGSize { NSHostingView(rootView: v).fittingSize }

    private func pill(_ axis: Axis, mistakes: Int = 2) -> RecordingPill {
        RecordingPill(percent: 96, mistakes: mistakes, showsWholePage: false, onToggleEye: {}, onDone: {}, axis: axis)
    }

    /// Smallest width at `height` that gets the side bar.
    static func switchWidth(height: CGFloat) -> CGFloat {
        var w = PageFit.singlePageMaxWidth
        while !PageFit.usesSideBar(width: w, height: height) { w += 1 }
        return w
    }

    @Test func sideBarNeedsTheMarginBesideTheSpread() {
        for h in [CGFloat(600), 760, 912, 1100] {
            let w = Self.switchWidth(height: h)
            #expect(PageFit.sideMargin(width: w, height: h) >= PageFit.sideBarNeed)
            #expect(PageFit.sideMargin(width: w - 1, height: h) < PageFit.sideBarNeed, "one point narrower is the bottom bar at \(h)")
            #expect(PageFit.usesSideBar(width: w + 400, height: h), "wider keeps it")
        }
        #expect(PageFit.usesSideBar(width: 1600, height: 912))
        #expect(!PageFit.usesSideBar(width: 1100, height: 760))
        #expect(!PageFit.usesSideBar(width: 900, height: 760))
        #expect(!PageFit.usesSideBar(width: 420, height: 760), "one page")
    }

    @Test func tinyAndNegativeSizesKeepTheBottomBar() {
        for (w, h) in [(CGFloat(0), CGFloat(0)), (100, 50), (-5, -5), (2000, 0), (2000, -10), (0, 900), (899, 100), (1e6, 1)] {
            #expect(!PageFit.usesSideBar(width: w, height: h) || h > 0, "\(w)x\(h)")
            #expect(PageFit.bottomInset(windowWidth: w, windowHeight: h) >= 0)
            #expect(PageFit.sideMargin(width: w, height: h).isFinite)
        }
        #expect(!PageFit.usesSideBar(width: 100, height: 50))
        #expect(!PageFit.usesSideBar(width: 2000, height: 0))
        #expect(!PageFit.usesSideBar(width: 0, height: 0), "before the first layout")
    }

    @Test func sideBarKeepsAFewPointsUnderThePageBottomBarKeepsItsInset() {
        #expect(PageFit.bottomInset(windowWidth: 1600, windowHeight: 912) == PageFit.sideBottomInset)
        #expect(PageFit.bottomInset(windowWidth: 900, windowHeight: 760) == PageFit.bottomBarInset(windowHeight: 760))
        #expect(PageFit.sideBottomInset < PageFit.bottomBarInset(windowHeight: 912))
    }

    /// The choice reads the window only: one bar state walked through idle, recording, hidden and back changes nothing.
    @Test func sameWindowSameLayoutInEveryBarState() {
        let state = RecitationBarState()
        for size in [CGSize(width: 1600, height: 912), CGSize(width: 1100, height: 760)] {
            func layout() -> (Bool, CGFloat) { (PageFit.usesSideBar(width: size.width, height: size.height), PageFit.bottomInset(windowWidth: size.width, windowHeight: size.height)) }
            let idle = layout()
            state.startRecording()
            #expect(layout() == idle, "recording")
            state.toggle()
            #expect(layout() == idle, "hidden")
            state.toggle(); state.endRecording()
            #expect(layout() == idle, "back to idle")
        }
    }

    @Test func uprightPillHasTheFixedWidthAndFitsTheMargin() {
        for l in AppLanguage.allCases {
            let v = pill(.vertical).environment(\.locale, l.locale).environment(\.layoutDirection, l.layoutDirection)
            let big = pill(.vertical, mistakes: 128).environment(\.locale, l.locale).environment(\.layoutDirection, l.layoutDirection)
            #expect(fit(v).width == RecordingPill.uprightWidth, "\(l)")
            #expect(fit(v).height > fit(v).width * 2, "\(l): upright")
            #expect(fit(big).width == RecordingPill.uprightWidth, "\(l): long count")
        }
        #expect(PageFit.sideBarWidth == RecordingPill.uprightWidth + RecitationControlBar.sideMargin + PageFit.barGap)
    }

    /// Every part fits inside the pill's 12 pt padding with a few points to spare, in every language and with long numbers.
    @Test func partsFitTheUprightPillWidth() {
        let inner = RecordingPill.uprightWidth - 24
        for l in AppLanguage.allCases {
            for n in [0, 3, 128, 1000] {
                let count = fit(MistakeCount(mistakes: n, centred: true).environment(\.locale, l.locale))
                #expect(count.width <= inner - 2, "\(l) \(n): \(count.width) of \(inner)")
            }
            let done = fit(DoneCircleButton(action: {}).environment(\.locale, l.locale))
            #expect(done.width <= inner - 2, "\(l) Done: \(done.width) of \(inner)")
            #expect(done.height >= 44 && DoneCircleButton.diameter >= 44, "44 pt hit target")
        }
    }

    /// One gap between every pair of neighbouring parts and the same padding above the first and below the last: the pill's height is
    /// exactly its four parts plus `uprightGap` five times (three gaps, two paddings), in every language and with long numbers.
    @Test func uprightGapsAreEqual() {
        let g = RecordingPill.uprightGap
        for l in AppLanguage.allCases {
            for n in [0, 3, 128] {
                let circle = fit(ScoreCircle(percent: 92).environment(\.locale, l.locale))
                let count = fit(MistakeCount(mistakes: n, centred: true).environment(\.locale, l.locale))
                let eye = fit(RoundIconButton(systemImage: "eye", label: "Show whole page", style: .plain, action: {}))
                let done = fit(DoneCircleButton(action: {}).environment(\.locale, l.locale))
                let pillSize = fit(RecordingPill(percent: 92, mistakes: n, showsWholePage: false, onToggleEye: {}, onDone: {}, axis: .vertical)
                    .environment(\.locale, l.locale).environment(\.layoutDirection, l.layoutDirection))
                let expected = 2 * g + circle.height + count.height + eye.height + done.height + 3 * g
                #expect(pillSize.height == expected, "\(l) \(n): \(pillSize.height) vs \(expected)")
            }
        }
    }

    /// The pill fits the window at the smallest size that gets the side bar, with room above and below.
    @Test func uprightPillFitsTheSmallestSideBarWindow() {
        let pill = fit(RecordingPill(percent: 92, mistakes: 128, showsWholePage: false, onToggleEye: {}, onDone: {}, axis: .vertical))
        #expect(pill.height + 2 * 40 < 600, "\(pill.height)")
    }

    @Test func horizontalPillIsUnchanged() {
        #expect(fit(pill(.horizontal)).height == RecordingPill.height)
    }

    @Test func idleBarStacksTheSameThreeButtons() {
        func bar(_ axis: Axis) -> CGSize { fit(IdleBar(axis: axis, isPreparing: false, onHistory: {}, onStart: {}, onSettings: {})) }
        let row = bar(.horizontal), column = bar(.vertical)
        #expect(row.height == RoundIconKind.primary.size && row.width == 52 + 68 + 52 + 28)
        #expect(column.height == CGFloat(52 + 68 + 52 + 28), "\(column)")
    }

    /// Idle and recording share one centre line, so starting a session does not move the bar sideways.
    @Test func idleAndRecordingShareTheCentreLine() {
        #expect(fit(IdleBar(axis: .vertical, isPreparing: false, onHistory: {}, onStart: {}, onSettings: {})).width == fit(pill(.vertical)).width)
    }

    /// The bar overlay lands on the trailing edge of the app language: right in English, left in Arabic.
    @Test func barStandsOnTheTrailingEdge() throws {
        for (direction, onLeft) in [(LayoutDirection.leftToRight, false), (.rightToLeft, true)] {
            let size = CGSize(width: 600, height: 500)
            let view = Color.clear.frame(width: size.width, height: size.height)
                .overlay(alignment: .trailing) { pill(.vertical).padding(.trailing, RecitationControlBar.sideMargin) }
                .background(Theme.background)
                .environment(\.layoutDirection, direction)
            let host = NSHostingView(rootView: view)
            host.frame = CGRect(origin: .zero, size: size)
            host.layoutSubtreeIfNeeded()
            let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)
            var minX = rep.pixelsWide, maxX = 0
            for y in 0..<rep.pixelsHigh { for x in 0..<rep.pixelsWide {
                let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB)
                if let c, c.redComponent > 0.7, c.blueComponent < 0.5 { minX = min(minX, x); maxX = max(maxX, x) }  // the gold Done
            } }
            let mid = Double(minX + maxX) / 2 / Double(rep.pixelsWide)
            #expect(onLeft ? mid < 0.5 : mid > 0.5, "\(direction): gold at \(mid)")
        }
    }
}

/// Real renders: the page frame height before (bottom bar) and after (side bar) at several window sizes.
@MainActor
final class SideBarRenderTests: XCTestCase {
    struct Gold { var top: CGFloat; var bottom: CGFloat; var left: CGFloat; var right: CGFloat }

    /// The gold frame in a render: top and bottom from the middle columns, left and right along a row clear of the hizb marker.
    static func frame(of rep: NSBitmapImageRep, scale: CGFloat) throws -> Gold {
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
        var left = -1, right = -1
        let row = top + (bottom - top) * 3 / 10
        for x in 0..<rep.pixelsWide where gold(x, row) { if left < 0 { left = x }; right = x }
        return Gold(top: CGFloat(top) / scale, bottom: CGFloat(bottom + 1) / scale, left: CGFloat(left) / scale, right: CGFloat(right + 1) / scale)
    }

    /// One page's cell in a window, as ContentView lays it out.
    static func cell(window: CGSize, sideBar: Bool) -> CGSize {
        let single = window.width < PageFit.singlePageMaxWidth
        let spacing = single ? 0 : PageFit.spreadSpacing(width: window.width)
        let inset = sideBar ? PageFit.sideBottomInset : PageFit.bottomBarInset(windowHeight: window.height)
        return CGSize(width: single ? window.width : (window.width - spacing) / 2, height: window.height - inset)
    }

    /// The outer frame edge of the spread, from the window edge, measured on a real render of the right page (odd, pinned left).
    func testMarginModelMatchesRealRenders() async throws {
        for size in [CGSize(width: 1512, height: 912), CGSize(width: 1700, height: 1000), CGSize(width: 1300, height: 800)] {
            let cell = Self.cell(window: size, sideBar: true)
            let web = try await PageWeb.load(page: 415, size: cell, align: .leading)
            let rep = try await PageWeb.snapshot(web)
            let g = try Self.frame(of: rep, scale: CGFloat(rep.pixelsHigh) / cell.height)
            let spacing = PageFit.spreadSpacing(width: size.width)
            let measured = size.width - (size.width / 2 + spacing / 2 + g.right)
            let model = PageFit.sideMargin(width: size.width, height: size.height)
            print("MARGIN \(size): model \(model), measured \(measured)")
            XCTAssertEqual(measured, model, accuracy: 4, "\(size)")
        }
    }

    private func frameHeight(window: CGSize, sideBar: Bool) async throws -> CGFloat {
        let cell = Self.cell(window: window, sideBar: sideBar)
        let web = try await PageWeb.load(page: 415, size: cell, align: .leading)
        let rep = try await PageWeb.snapshot(web)
        let g = try Self.frame(of: rep, scale: CGFloat(rep.pixelsHigh) / cell.height)
        return g.bottom - g.top
    }

    func testFrameHeightBeforeAndAfter() async throws {
        var lines: [String] = []
        var windows = [CGSize(width: 1512, height: 912), CGSize(width: 1100, height: 760), CGSize(width: 900, height: 760), CGSize(width: 420, height: 760)]
        for h in [CGFloat(912), 760] {
            let w = SideBarTests.switchWidth(height: h)
            windows += [CGSize(width: w - 1, height: h), CGSize(width: w, height: h), CGSize(width: w + 1, height: h), CGSize(width: w + 200, height: h)]
        }
        for size in windows {
            let used = PageFit.usesSideBar(width: size.width, height: size.height)
            let before = try await frameHeight(window: size, sideBar: false)
            let side = try await frameHeight(window: size, sideBar: true)
            let after = used ? side : before
            lines.append("\(Int(size.width))x\(Int(size.height)): before \(String(format: "%.1f", before)), after \(String(format: "%.1f", after)), \(used ? "side" : "bottom") bar")
            // The side layout is never shorter than the bottom one where the app uses it (a point of slack for pixel rounding).
            if used { XCTAssertGreaterThanOrEqual(side, before - 1, "side bar not shorter at \(size)") }
        }
        print("FRAME HEIGHTS\n" + lines.joined(separator: "\n"))
    }
}
