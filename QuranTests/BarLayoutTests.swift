import AppKit
import SwiftUI
import Testing
import XCTest
@testable import Quran

/// The bar: an upright column floating over the pages at the trailing edge. It never changes where a page is.
@MainActor
struct BarLayoutTests {
    private func fit<V: View>(_ v: V) -> CGSize { NSHostingView(rootView: v).fittingSize }

    private func pill(mistakes: Int = 2) -> RecordingPill {
        RecordingPill(percent: 96, mistakes: mistakes, showsWholePage: false, onToggleEye: {}, onDone: {})
    }

    private func isolatedSettings() -> AppSettings { AppSettings(defaults: UserDefaults(suiteName: "BarLayoutTests.\(UUID().uuidString)")!) }

    /// The frame trials only ever narrow a page: full is the cell, A and B trim what the page fills (cell or height-limited), C caps at 420.
    @Test func frameVariantsOnlyNarrow() {
        for (cell, height) in [(CGFloat(438), CGFloat(876)), (736, 856), (1100, 900)] {
            let natural = min(cell, height * 0.64)
            #expect(FrameVariant.full.width(cell: cell, height: height) == cell)
            #expect(FrameVariant.trim.width(cell: cell, height: height) == natural * 0.9)
            #expect(FrameVariant.narrow.width(cell: cell, height: height) == natural * 0.8)
            #expect(FrameVariant.capped.width(cell: cell, height: height) == min(cell, 420))
        }
    }

    /// Every part fits inside the pill's 12 pt padding with a few points to spare, in every language and digit style, long numbers too.
    @Test func partsFitThePillWidth() {
        let inner = RecordingPill.width - 24
        for l in AppLanguage.allCases {
            for digits in DigitStyle.allCases {
                let locale = digits.locale(from: l.locale)
                for n in [0, 3, 128, 1000] {
                    let count = fit(MistakeCount(mistakes: n).environment(\.locale, locale))
                    #expect(count.width <= inner - 2, "\(l) \(digits) \(n): \(count.width) of \(inner)")
                }
            }
            let done = fit(DoneCircleButton(action: {}).environment(\.locale, l.locale))
            #expect(done.width <= inner - 2, "\(l) Done: \(done.width) of \(inner)")
            // Hit targets are 44 pt and up; they may need to grow for fingers on a phone later (nothing is built for phones now).
            #expect(done.height >= 44 && DoneCircleButton.diameter >= 44)
        }
    }

    /// One gap between every pair of neighbouring parts and the same padding above the first and below the last: the pill's height is
    /// exactly its four parts plus `gap` five times (three gaps, two paddings), in every language and with long numbers.
    @Test func gapsAreEqual() {
        let g = RecordingPill.gap
        for l in AppLanguage.allCases {
            for n in [0, 3, 128] {
                let circle = fit(ScoreCircle(percent: 92).environment(\.locale, l.locale))
                let count = fit(MistakeCount(mistakes: n).environment(\.locale, l.locale))
                let eye = fit(RoundIconButton(systemImage: "eye", label: "Show whole page", style: .plain, action: {}))
                let done = fit(DoneCircleButton(action: {}).environment(\.locale, l.locale))
                let size = fit(RecordingPill(percent: 92, mistakes: n, showsWholePage: false, onToggleEye: {}, onDone: {})
                    .environment(\.locale, l.locale).environment(\.layoutDirection, l.layoutDirection))
                let expected = 2 * g + circle.height + count.height + eye.height + done.height + 3 * g
                #expect(size.height == expected, "\(l) \(n): \(size.height) vs \(expected)")
            }
        }
    }

    /// The pill fits the smallest allowed window (760 high) with room above and below, even with a long count.
    @Test func pillFitsTheSmallestWindow() {
        let tall = fit(RecordingPill(percent: 92, mistakes: 128, showsWholePage: false, onToggleEye: {}, onDone: {}))
        #expect(tall.height + 2 * 40 < 760, "\(tall.height)")
    }

    /// Idle and recording share one centre line, so starting a session does not move the bar sideways.
    @Test func idleAndRecordingShareTheCentreLine() {
        #expect(fit(IdleBar(isPreparing: false, onHistory: {}, onStart: {}, onSettings: {})).width == fit(pill()).width)
    }

    /// Idle and recording are laid over each other while they cross-fade: the stack must be no bigger than the pill, so the pill
    /// never moves during the fade.
    @Test func crossFadeStackIsAsBigAsThePill() {
        let stacked = ZStack {
            IdleBar(isPreparing: false, onHistory: {}, onStart: {}, onSettings: {})
            pill()
        }
        #expect(fit(stacked) == fit(pill()))
    }

    /// A window with the real bar in the real overlay slot of `mushafStage` (the path ContentView uses), as an image.
    private func stageImage(state: RecitationBarState, direction: LayoutDirection, size: CGSize) throws -> NSBitmapImageRep {
        let view = Color.clear
            .mushafStage(background: Theme.background, overlay: { EmptyView() }, bar: { RecitationControlBar(state: state, onStartReciting: {}, onStopReciting: {}, onHistory: {}, onSettings: {}) })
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

    /// The bar lands on the trailing edge of the app language, through `mushafStage`: right in English, left in Arabic, idle (the mic is
    /// gold) and recording (Done is gold), 16 pt from the window edge, vertically centred.
    @Test func barStandsOnTheTrailingEdge() throws {
        let size = CGSize(width: 600, height: 500)
        for recording in [false, true] {
            for (direction, onLeft) in [(LayoutDirection.leftToRight, false), (.rightToLeft, true)] {
                let state = RecitationBarState()
                if recording { state.startRecording(settings: isolatedSettings()) }
                let rep = try stageImage(state: state, direction: direction, size: size)
                var minX = rep.pixelsWide, maxX = 0
                for y in 0..<rep.pixelsHigh { for x in 0..<rep.pixelsWide where isGold(rep, x, y) { minX = min(minX, x); maxX = max(maxX, x) } }
                let scale = Double(rep.pixelsWide) / size.width
                let centre = Double(minX + maxX) / 2 / scale
                let expected = Double(RecitationControlBar.sideMargin + RecordingPill.width / 2)
                #expect(abs((onLeft ? centre : size.width - centre) - expected) < 3, "\(direction) recording \(recording): \(centre)")
            }
        }
    }

    /// The eye hint sits beside the pill, level with the eye (not with the pill's middle), never overlaps the pill, and stays inside the
    /// window with a margin even in a narrow one (it wraps), English and Arabic.
    @Test func eyeHintIsLevelWithTheEyeBesideThePillAndInsideTheWindow() throws {
        for size in [CGSize(width: 560, height: 520), CGSize(width: 420, height: 520), CGSize(width: 756, height: 520)] {
            for direction in [LayoutDirection.leftToRight, .rightToLeft] {
                let plain = RecitationBarState(); plain.startRecording(settings: isolatedSettings())
                let hinted = RecitationBarState(); hinted.startRecording(settings: isolatedSettings()); hinted.toggleEye(hintFor: .seconds(60))
                let a = try stageImage(state: plain, direction: direction, size: size)
                let b = try stageImage(state: hinted, direction: direction, size: size)
                let scale = CGFloat(a.pixelsWide) / size.width
                let pillEdge = RecitationControlBar.sideMargin + RecordingPill.width
                // The hint is what differs between the two images outside the pill (the eye icon inside it changes too).
                var minX = 99999, maxX = -1, minY = 99999, maxY = -1
                for y in 0..<a.pixelsHigh { for x in 0..<a.pixelsWide {
                    let px = CGFloat(x) / scale
                    guard direction == .leftToRight ? px < size.width - pillEdge : px > pillEdge else { continue }
                    guard let ca = a.colorAt(x: x, y: y)?.usingColorSpace(.sRGB), let cb = b.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                    if abs(ca.redComponent - cb.redComponent) > 0.05 { minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y) }
                } }
                #expect(maxX >= 0, "\(direction) \(size): the hint is drawn")
                let pillH = fit(pill()).height
                let g = RecordingPill.gap
                let count = fit(MistakeCount(mistakes: 0)).height
                let eyeCentre = (size.height - pillH) / 2 + g + 52 + g + count + g + 22
                let left = CGFloat(minX) / scale, right = CGFloat(maxX + 1) / scale
                #expect(abs(CGFloat(minY + maxY) / 2 / scale - eyeCentre) <= 3, "\(direction) \(size): hint centre vs eye \(eyeCentre)")
                if direction == .leftToRight {
                    #expect(right <= size.width - pillEdge - 6, "\(direction) \(size): clear of the pill")
                    #expect(left >= RecitationControlBar.sideMargin - 2, "\(direction) \(size): inside the window with a margin (left \(left))")
                } else {
                    #expect(left >= pillEdge + 6, "\(direction) \(size): clear of the pill")
                    #expect(right <= size.width - RecitationControlBar.sideMargin + 2, "\(direction) \(size): inside the window with a margin (right \(right))")
                }
            }
        }
    }

    /// The hint does not catch clicks, so the page under it keeps its taps (red words, click to hide the bar) while it shows. SwiftUI cannot
    /// be asked where a click lands without a visible window, so this reads the hit-testing modifier's value off the view.
    @Test func eyeHintHasHitTestingOff() {
        func hitTestingValue(_ any: Any) -> Bool? {
            let m = Mirror(reflecting: any)
            if String(describing: type(of: any)).contains("_AllowsHitTestingModifier"), let v = m.children.first?.value as? Bool { return v }
            for child in m.children { if let v = hitTestingValue(child.value) { return v } }
            return nil
        }
        #expect(hitTestingValue(EyeHint(showsWholePage: false).body) == false)
    }

    /// The History/Session overlay keeps its content clear of the bar: its trailing padding is the bar's clearance (pill, margin, gap).
    @Test func overlayKeepsClearOfTheBar() {
        #expect(PageFit.barClearance == RecordingPill.width + RecitationControlBar.sideMargin + 8)
        #expect(OverlayHost.trailingPadding(sideInset: PageFit.barClearance) == PageFit.barClearance)
        #expect(OverlayHost.trailingPadding(sideInset: PageFit.barClearance) >= RecordingPill.width + RecitationControlBar.sideMargin)
        #expect(OverlayHost.trailingPadding(sideInset: 0) == 48, "no bar showing: the usual padding")
    }

    /// The real spread layout (`PageSpread`, the view ContentView uses) inside the real stage: each page is in its `PageFit.cell`, the
    /// spread is centred in the whole window, 4 pt is kept under it, and no bar state moves anything, at several sizes.
    @Test func spreadGeometryIsTheSameInEveryBarState() {
        final class Frames { var left = CGRect.zero, right = CGRect.zero }
        func frames(_ configure: (RecitationBarState) -> Void, size: CGSize) -> Frames {
            let state = RecitationBarState()
            configure(state)
            let f = Frames()
            func probe(_ set: @escaping (CGRect) -> Void) -> some View {
                GeometryReader { g in let _ = { set(g.frame(in: .global)) }(); Color.clear }
            }
            let single = size.width < PageFit.singlePageMaxWidth
            let view = PageSpread(singlePage: single, windowWidth: size.width) { probe { f.left = $0 } } right: { probe { f.right = $0 } }
                .mushafStage(background: Theme.background, overlay: { EmptyView() }, bar: { RecitationControlBar(state: state, onStartReciting: {}, onStopReciting: {}, onHistory: {}, onSettings: {}) })
                .frame(width: size.width, height: size.height)
            let host = NSHostingView(rootView: view)
            host.frame = CGRect(origin: .zero, size: size)
            host.layoutSubtreeIfNeeded()
            return f
        }
        let states: [(String, (RecitationBarState) -> Void)] = [
            ("idle", { _ in }),
            ("preparing", { $0.beginPreparing() }),
            ("recording", { $0.startRecording(settings: self.isolatedSettings()) }),
            ("hint", { $0.startRecording(settings: self.isolatedSettings()); $0.toggleEye(hintFor: .seconds(60)) }),
            ("hidden", { $0.toggle() }),
        ]
        for size in [CGSize(width: 420, height: 760), CGSize(width: 756, height: 949), CGSize(width: 900, height: 880), CGSize(width: 1512, height: 912)] {
            let cell = PageFit.cell(windowWidth: size.width, windowHeight: size.height)
            let idle = frames({ _ in }, size: size)
            #expect(idle.right.size == cell, "right page in its cell at \(size): \(idle.right.size) vs \(cell)")
            #expect(idle.right.maxY == size.height - PageFit.bottomMargin && idle.right.minY == 0, "whole height less the bottom margin at \(size)")
            if size.width < PageFit.singlePageMaxWidth {
                #expect(idle.right.minX == 0 && idle.right.maxX == size.width, "one page spans the window at \(size)")
            } else {
                #expect(idle.left.size == cell && abs(idle.left.minX + (size.width - idle.right.maxX)) < 0.01, "spread centred in the whole window at \(size)")
                #expect(abs(idle.right.minX - idle.left.maxX - PageFit.spreadSpacing(width: size.width)) < 0.01, "spacing at \(size)")
            }
            for (name, configure) in states {
                let f = frames(configure, size: size)
                #expect(f.left == idle.left && f.right == idle.right, "\(name) at \(size)")
            }
        }
    }
}

/// Real renders: the page frame height before (the bottom bar reserved room under the pages) and after (the pages use the whole height).
@MainActor
final class BarRenderTests: XCTestCase {
    /// What main reserved under the pages for the bottom bar: the bar's 76 pt pill and 28 pt padding, 6 pt clearance, the text's air
    /// above the frame (3 pt + 5.3% of the page height) and the 12 pt footer row. Kept only to measure "before".
    static func legacyBottomInset(windowHeight h: CGFloat) -> CGFloat {
        let pageHeight = max(0, h - 20 - 12)
        return max(0, (76 + 28 + 6 - 12 - 3 - 0.053 * pageHeight) / (1 - 0.053))
    }

    /// One page's cell in a window, as ContentView lays it out.
    static func cell(window: CGSize, before: Bool) -> CGSize {
        let after = PageFit.cell(windowWidth: window.width, windowHeight: window.height)
        return before ? CGSize(width: after.width, height: window.height - legacyBottomInset(windowHeight: window.height)) : after
    }

    /// Height of the gold frame in a render, from its first to its last gold row in the middle columns.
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
        return CGFloat(bottom + 1 - top) / scale
    }

    func testFrameHeightBeforeAndAfter() async throws {
        var lines: [String] = []
        for size in [CGSize(width: 1512, height: 912), CGSize(width: 900, height: 880), CGSize(width: 756, height: 949), CGSize(width: 420, height: 760), CGSize(width: 1100, height: 760)] {
            var heights: [CGFloat] = []
            for before in [true, false] {
                let cell = Self.cell(window: size, before: before)
                let web = try await PageWeb.load(page: 415, size: cell, align: size.width < PageFit.singlePageMaxWidth ? .center : .leading)
                let rep = try await PageWeb.snapshot(web)
                heights.append(try Self.frameHeight(of: rep, scale: CGFloat(rep.pixelsHigh) / cell.height))
            }
            lines.append("\(Int(size.width))x\(Int(size.height)): before \(String(format: "%.1f", heights[0])), after \(String(format: "%.1f", heights[1]))")
            XCTAssertGreaterThanOrEqual(heights[1], heights[0] - 1, "the pages are never shorter than before at \(size) (a point of pixel rounding)")
        }
        print("FRAME HEIGHTS\n" + lines.joined(separator: "\n"))
    }
}
