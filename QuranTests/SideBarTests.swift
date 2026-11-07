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
            #expect(PageFit.sideMargin(width: w, height: h) >= PageFit.sideBarNeed(width: w, height: h))
            #expect(PageFit.sideMargin(width: w - 1, height: h) < PageFit.sideBarNeed(width: w - 1, height: h), "one point narrower is the bottom bar at \(h)")
            #expect(PageFit.usesSideBar(width: w + 400, height: h), "wider keeps it")
        }
        #expect(PageFit.usesSideBar(width: 2000, height: 1117), "wide display")
        #expect(!PageFit.usesSideBar(width: 1728, height: 1117), "16-inch full screen: pages fill it, no room beside them")
        #expect(!PageFit.usesSideBar(width: 1100, height: 760))
        #expect(!PageFit.usesSideBar(width: 900, height: 760))
        #expect(!PageFit.usesSideBar(width: 420, height: 760), "one page")
    }

    @Test func tinyAndNegativeSizesKeepTheBottomBar() {
        for (w, h) in [(CGFloat(0), CGFloat(0)), (100, 50), (-5, -5), (2000, 0), (2000, -10), (0, 900), (899, 100), (2000, 30), (1e6, 1), (1e6, 479), (-1e6, 900)] {
            #expect(!PageFit.usesSideBar(width: w, height: h), "\(w)x\(h)")
            #expect(PageFit.bottomInset(windowWidth: w, windowHeight: h) >= 0)
            #expect(PageFit.sideMargin(width: w, height: h).isFinite)
        }
        #expect(PageFit.usesSideBar(width: 5000, height: PageFit.minSideBarHeight), "the minimum height itself is allowed when wide")
    }

    @Test func sideBarKeepsAFewPointsUnderThePageBottomBarKeepsItsInset() {
        #expect(PageFit.bottomInset(windowWidth: 1600, windowHeight: 912) == PageFit.sideBottomInset)
        #expect(PageFit.bottomInset(windowWidth: 900, windowHeight: 760) == PageFit.bottomBarInset(windowHeight: 760))
        #expect(PageFit.sideBottomInset < PageFit.bottomBarInset(windowHeight: 912))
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
            for digits in DigitStyle.allCases {
                let locale = digits.locale(from: l.locale)
                for n in [0, 3, 128, 1000] {
                    let count = fit(MistakeCount(mistakes: n, centred: true).environment(\.locale, locale))
                    #expect(count.width <= inner - 2, "\(l) \(digits) \(n): \(count.width) of \(inner)")
                }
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

    /// A window with the real bar in the real overlay slot of `mushafStage` (the path ContentView uses), as an image.
    private func stageImage(state: RecitationBarState, direction: LayoutDirection, size: CGSize) throws -> NSBitmapImageRep {
        let view = Color.clear
            .mushafStage(background: Theme.background, barAlignment: .trailing, overlay: { EmptyView() }, bar: { RecitationControlBar(state: state, axis: .vertical, onStartReciting: {}, onStopReciting: {}, onHistory: {}, onSettings: {}) })
            .frame(width: size.width, height: size.height)
            .environment(\.layoutDirection, direction)
        let host = NSHostingView(rootView: view)
        host.frame = CGRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()
        let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        return rep
    }

    private func isGold(_ rep: NSBitmapImageRep, _ x: Int, _ y: Int) -> Bool {
        guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { return false }
        return c.redComponent > 0.7 && c.blueComponent < 0.5
    }

    /// The bar lands on the trailing edge of the app language, through `mushafStage(barAlignment:)`: right in English, left in Arabic,
    /// idle (the mic is gold) and recording (Done is gold), 16 pt from the window edge.
    @Test func barStandsOnTheTrailingEdge() throws {
        let size = CGSize(width: 600, height: 500)
        for recording in [false, true] {
            for (direction, onLeft) in [(LayoutDirection.leftToRight, false), (.rightToLeft, true)] {
                let state = RecitationBarState()
                if recording { state.startRecording(settings: AppSettings(defaults: UserDefaults(suiteName: "SideBarTests.\(UUID().uuidString)")!)) }
                let rep = try stageImage(state: state, direction: direction, size: size)
                var minX = rep.pixelsWide, maxX = 0
                for y in 0..<rep.pixelsHigh { for x in 0..<rep.pixelsWide where isGold(rep, x, y) { minX = min(minX, x); maxX = max(maxX, x) } }
                let scale = Double(rep.pixelsWide) / size.width
                let mid = Double(minX + maxX) / 2 / Double(rep.pixelsWide)
                #expect(onLeft ? mid < 0.5 : mid > 0.5, "\(direction) recording \(recording): gold at \(mid)")
                // The pill (or the idle column) is 92 pt wide, centred 16 + 46 pt from its edge.
                let centre = Double(minX + maxX) / 2 / scale
                let expected = Double(RecitationControlBar.sideMargin + RecordingPill.uprightWidth / 2)
                #expect(abs((onLeft ? centre : size.width - centre) - expected) < 3, "\(direction) recording \(recording): \(centre)")
            }
        }
    }

    /// The eye hint sits beside the pill, level with the eye (not with the pill's middle), and never overlaps the pill.
    @Test func eyeHintIsLevelWithTheEyeAndBesideThePill() async throws {
        let size = CGSize(width: 560, height: 520)
        for direction in [LayoutDirection.leftToRight, .rightToLeft] {
            let defaults = { AppSettings(defaults: UserDefaults(suiteName: "SideBarTests.\(UUID().uuidString)")!) }
            let plain = RecitationBarState(); plain.startRecording(settings: defaults())
            let hinted = RecitationBarState(); hinted.startRecording(settings: defaults()); hinted.toggleEye(hintFor: .seconds(60))
            let a = try stageImage(state: plain, direction: direction, size: size)
            let b = try stageImage(state: hinted, direction: direction, size: size)
            let scale = CGFloat(a.pixelsWide) / size.width
            let pillEdge = RecitationControlBar.sideMargin + RecordingPill.uprightWidth
            // The hint is what differs between the two images outside the pill (the eye icon inside it changes too).
            var minX = 99999, maxX = -1, minY = 99999, maxY = -1
            for y in 0..<a.pixelsHigh { for x in 0..<a.pixelsWide {
                let px = CGFloat(x) / scale
                guard direction == .leftToRight ? px < size.width - pillEdge : px > pillEdge else { continue }
                guard let ca = a.colorAt(x: x, y: y)?.usingColorSpace(.sRGB), let cb = b.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                if abs(ca.redComponent - cb.redComponent) > 0.05 { minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y) }
            } }
            #expect(maxX >= 0, "\(direction): the hint is drawn")
            let pill = RecordingPill(percent: 100, mistakes: 0, showsWholePage: false, onToggleEye: {}, onDone: {}, axis: .vertical)
            let pillH = NSHostingView(rootView: pill).fittingSize.height
            let g = RecordingPill.uprightGap
            let count = NSHostingView(rootView: MistakeCount(mistakes: 0, centred: true)).fittingSize.height
            let eyeCentre = (size.height - pillH) / 2 + g + 52 + g + count + g + 22
            let hintCentreY = CGFloat(minY + maxY) / 2 / scale
            let hintLeft = CGFloat(minX) / scale, hintRight = CGFloat(maxX + 1) / scale
            #expect(abs(hintCentreY - eyeCentre) <= 3, "\(direction): hint at \(hintCentreY), eye at \(eyeCentre)")
            if direction == .leftToRight { #expect(hintRight <= size.width - pillEdge - 6, "\(direction): hint right \(hintRight)") }
            else { #expect(hintLeft >= pillEdge + 6, "\(direction): hint left \(hintLeft)") }
        }
    }

    /// Idle and recording are laid over each other while they cross-fade: the stack must be no bigger than the pill, so the pill
    /// never moves during the fade.
    @Test func crossFadeStackIsAsBigAsThePill() {
        let stacked = ZStack {
            IdleBar(axis: .vertical, isPreparing: false, onHistory: {}, onStart: {}, onSettings: {})
            pill(.vertical)
        }
        #expect(fit(stacked) == fit(pill(.vertical)))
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

    /// The outer frame edge of the spread, from the window edge, measured on real renders of both pages: the right page (odd, pinned
    /// left in its cell, bar on the right in English) and the left page (even, pinned right, bar on the left in Arabic).
    func testMarginModelMatchesRealRendersOnBothSides() async throws {
        for size in [CGSize(width: 1512, height: 912), CGSize(width: 1800, height: 1000), CGSize(width: 1300, height: 800)] {
            let cell = Self.cell(window: size, sideBar: true)
            let spacing = PageFit.spreadSpacing(width: size.width)
            let model = PageFit.sideMargin(width: size.width, height: size.height)
            for (page, align) in [(415, MushafPageView.TextAlign.leading), (416, .trailing)] {
                let web = try await PageWeb.load(page: page, size: cell, align: align)
                let rep = try await PageWeb.snapshot(web)
                let g = try Self.frame(of: rep, scale: CGFloat(rep.pixelsHigh) / cell.height)
                let measured = page % 2 == 1 ? size.width - (size.width / 2 + spacing / 2 + g.right) : g.left
                print("MARGIN \(size) p\(page): model \(model), measured \(measured)")
                XCTAssertEqual(measured, model, accuracy: 4, "\(size) page \(page)")
                XCTAssertGreaterThanOrEqual(measured, model - 0.5, "the model never promises more room than there is")
            }
        }
    }

    /// The hizb marker on a page whose marker sits mid-height (19 on the right, 594 on the left) and the frame never touch the bar, at the
    /// switch line and one point above it, at two heights, English (bar right, beside the right page) and Arabic (bar left, beside the left).
    func testBarClearsMarkerAndFrameAtTheSwitch() async throws {
        let pillWidth = RecordingPill.uprightWidth, edge = RecitationControlBar.sideMargin
        for h in [CGFloat(912), 760] {
            let w0 = SideBarTests.switchWidth(height: h)
            for w in [w0, w0 + 1, w0 + 100] {
                let size = CGSize(width: w, height: h)
                let cell = Self.cell(window: size, sideBar: true)
                let spacing = PageFit.spreadSpacing(width: w)
                for (page, align) in [(19, MushafPageView.TextAlign.leading), (594, .trailing)] {
                    let web = try await PageWeb.load(page: page, size: cell, align: align)
                    let json = try await web.evaluateJavaScript("""
                    (function(){ var h = document.getElementById('crop-hizbMarker').getBoundingClientRect();
                    return JSON.stringify({vis: document.getElementById('crop-hizbMarker').style.visibility, l: h.left, r: h.right, t: h.top, b: h.bottom}); })()
                    """) as? String
                    let m = try JSONDecoder().decode([String: Either].self, from: Data(try XCTUnwrap(json).utf8))
                    XCTAssertEqual(m["vis"]?.string, "visible", "page \(page) has a visible marker")
                    let left = m["l"]?.number ?? 0, right = m["r"]?.number ?? 0
                    let rep = try await PageWeb.snapshot(web)
                    let g = try Self.frame(of: rep, scale: CGFloat(rep.pixelsHigh) / cell.height)
                    if page % 2 == 1 {
                        let pillLeft = w - edge - pillWidth, cellX = (w + spacing) / 2
                        XCTAssertLessThanOrEqual(cellX + right + PageFit.barGap - 1.5, pillLeft, "\(size) page \(page): marker clears the right bar")
                        XCTAssertLessThan(cellX + g.right, cellX + left, "frame ends before the marker")
                    } else {
                        let pillRight = edge + pillWidth
                        XCTAssertGreaterThanOrEqual(left - PageFit.barGap + 1.5, pillRight, "\(size) page \(page): marker clears the left bar")
                        XCTAssertGreaterThan(g.left, right, "frame starts after the marker")
                    }
                }
            }
        }
    }

    /// A JSON value that is a string or a number.
    private enum Either: Decodable {
        case string(String), number(Double)
        init(from decoder: Decoder) throws {
            let c = try decoder.singleValueContainer()
            if let n = try? c.decode(Double.self) { self = .number(n) } else { self = .string(try c.decode(String.self)) }
        }
        var string: String? { if case .string(let s) = self { return s }; return nil }
        var number: Double? { if case .number(let n) = self { return n }; return nil }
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
