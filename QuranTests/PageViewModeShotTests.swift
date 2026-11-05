import XCTest
import SwiftUI
import WebKit
@testable import Quran

/// Page view-mode pictures, written when QURAN_SHOT_DIR is set: an offscreen web view, never a window on any screen.
@MainActor
final class PageViewModeShotTests: XCTestCase {
    func testWritePagePictures() async throws {
        guard let dir = ProcessInfo.processInfo.environment["QURAN_SHOT_DIR"] else { throw XCTSkip("set QURAN_SHOT_DIR to write pictures") }
        let db = Q.database
        let page = 415
        let flats = try XCTUnwrap(db.flatIndicesByPage[page])
        var snapshot = TrackerSnapshot()
        snapshot.phase = .tracking
        snapshot.bound = flats[0]
        snapshot.currentWord = flats[22]
        for (i, flat) in flats[..<22].enumerated() { snapshot.statuses[flat] = [3, 11].contains(i) ? .correctAfterMistake : .correct }
        let url = try XCTUnwrap(QuranPageStore().svgURL(for: page))
        for (name, showAll) in [("eye-off", false), ("eye-on", true)] {
            let states = wordRenderStates(page: page, snapshot: snapshot, database: db, showAll: showAll)
            let host = NSHostingView(rootView: MushafPageView(svgURL: url, wordStates: states).frame(width: 520, height: 760))
            host.frame = NSRect(x: 0, y: 0, width: 520, height: 760)
            host.layoutSubtreeIfNeeded()
            let web = try XCTUnwrap(Self.webView(in: host))
            for _ in 0..<100 where web.isLoading || web.url == nil { try await Task.sleep(for: .milliseconds(100)) }
            try await Task.sleep(for: .seconds(1.5))
            let config = WKSnapshotConfiguration()
            let image = try await web.takeSnapshot(configuration: config)
            let rep = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(image.tiffRepresentation)))
            try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: "\(dir)/\(name).png"))
        }
    }

    /// A spread at window sizes, with the bar's footprint drawn: how much of the window the pages use.
    func testWriteSizingPictures() async throws {
        guard let dir = ProcessInfo.processInfo.environment["QURAN_SHOT_DIR"] else { throw XCTSkip("set QURAN_SHOT_DIR to write pictures") }
        let tag = ProcessInfo.processInfo.environment["QURAN_SHOT_TAG"] ?? "after"
        let store = QuranPageStore()
        for (name, size) in [("typical", CGSize(width: 1512, height: 912)), ("small", CGSize(width: 900, height: 760)), ("narrow", CGSize(width: 420, height: 760))] {
            let single = size.width < 700
            let pages = single ? [415] : [416, 415]
            let spread = HStack(spacing: single ? 0 : (tag == "before" ? min(106, max(24, size.width * 0.07)) : PageFit.spreadSpacing(width: size.width))) {
                ForEach(pages, id: \.self) { page in
                    MushafPageView(svgURL: store.svgURL(for: page)!, textAlign: single ? .center : (page % 2 == 1 ? .leading : .trailing))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .padding(.bottom, tag == "before" ? 0 : PageFit.bottomInset)
            .frame(width: size.width, height: size.height)
            let host = NSHostingView(rootView: spread)
            host.frame = NSRect(origin: .zero, size: size)
            host.layoutSubtreeIfNeeded()
            let webs = Self.webViews(in: host)
            for web in webs { for _ in 0..<100 where web.isLoading || web.url == nil { try await Task.sleep(for: .milliseconds(100)) } }
            try await Task.sleep(for: .seconds(1.5))
            // WKWebView snapshots do not include siblings: draw each at its place on a dark window with the bar footprint.
            let canvas = NSImage(size: size)
            canvas.lockFocus()
            NSColor(red: 0.141, green: 0.137, blue: 0.133, alpha: 1).setFill()
            NSRect(origin: .zero, size: size).fill()
            for web in webs {
                let image = try await web.takeSnapshot(configuration: WKSnapshotConfiguration())
                let frame = web.convert(web.bounds, to: host)
                image.draw(in: NSRect(x: frame.minX, y: host.isFlipped ? size.height - frame.maxY : frame.minY, width: frame.width, height: frame.height))
            }
            // The pill's footprint: where the bar sits (centred, 300 x 64 plus the 28 pt bottom padding).
            NSColor(red: 0.17, green: 0.17, blue: 0.16, alpha: 0.96).setFill()
            NSBezierPath(roundedRect: NSRect(x: size.width / 2 - 150, y: 28, width: 300, height: 64), xRadius: 32, yRadius: 32).fill()
            canvas.unlockFocus()
            let rep = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(canvas.tiffRepresentation)))
            try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: "\(dir)/size-\(tag)-\(name).png"))
        }
    }

    /// The eye's reveal, frozen at steps: frames written when QURAN_SHOT_DIR is set. In: 8 frames over the full 0.55 s; out: 4 over 0.15 s.
    func testWriteTransitionFrames() async throws {
        guard let dir = ProcessInfo.processInfo.environment["QURAN_SHOT_DIR"] else { throw XCTSkip("set QURAN_SHOT_DIR to write pictures") }
        let db = Q.database
        let page = 415
        let flats = try XCTUnwrap(db.flatIndicesByPage[page])
        var snapshot = TrackerSnapshot()
        snapshot.phase = .tracking
        snapshot.bound = flats[0]
        snapshot.currentWord = flats[22]
        for (i, flat) in flats[..<22].enumerated() { snapshot.statuses[flat] = [3, 11].contains(i) ? .correctAfterMistake : .correct }
        let off = wordRenderStates(page: page, snapshot: snapshot, database: db)
        let on = wordRenderStates(page: page, snapshot: snapshot, database: db, showAll: true)
        let url = try XCTUnwrap(QuranPageStore().svgURL(for: page))
        let host = NSHostingView(rootView: MushafPageView(svgURL: url, wordStates: off).frame(width: 520, height: 760))
        host.frame = NSRect(x: 0, y: 0, width: 520, height: 760)
        host.layoutSubtreeIfNeeded()
        let web = try XCTUnwrap(Self.webView(in: host))
        for _ in 0..<100 where web.isLoading || web.url == nil { try await Task.sleep(for: .milliseconds(100)) }
        try await Task.sleep(for: .seconds(1.5))
        var next = snapshot
        next.statuses[flats[22]] = .correct
        next.statuses[flats[23]] = .correct
        next.currentWord = flats[23]
        let recited = wordRenderStates(page: page, snapshot: next, database: db)
        for (name, target, times) in [("fade-in", on, [0, 75, 150, 225, 300, 375, 450, 550]), ("fade-out", off, [0, 50, 100, 150]), ("recite", recited, [0, 40, 80, 120, 160, 200, 240])] {
            let json = String(decoding: try JSONEncoder().encode(target), as: UTF8.self)
            _ = try await web.evaluateJavaScript("window.__fadeManual = true; setWordStates(\(json)); 0")
            for (n, ms) in times.enumerated() {
                _ = try await web.evaluateJavaScript("__revealSeek(\(ms)); 0")
                try await Task.sleep(for: .milliseconds(150))
                let began = ContinuousClock.now
                let image = try await web.takeSnapshot(configuration: WKSnapshotConfiguration())
                print("\(name) \(ms) ms: snapshot took \(ContinuousClock.now - began)")
                let rep = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(image.tiffRepresentation)))
                try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: "\(dir)/\(name)-\(n).png"))
            }
            _ = try await web.evaluateJavaScript("__revealSeek(1000); 0")
        }
    }

    /// The page's delay maths is the Swift one, and a step of the animation on the busiest page is cheap.
    func testRevealDelayMatchesAndIsCheap() async throws {
        let db = Q.database
        let page = try XCTUnwrap(db.flatIndicesByPage.max { $0.value.count < $1.value.count }?.key)
        var locating = TrackerSnapshot()
        locating.phase = .locating
        let url = try XCTUnwrap(QuranPageStore().svgURL(for: page))
        let host = NSHostingView(rootView: MushafPageView(svgURL: url, wordStates: wordRenderStates(page: page, snapshot: locating, database: db)).frame(width: 520, height: 760))
        host.frame = NSRect(x: 0, y: 0, width: 520, height: 760)
        host.layoutSubtreeIfNeeded()
        let web = try XCTUnwrap(Self.webView(in: host))
        for _ in 0..<100 where web.isLoading || web.url == nil { try await Task.sleep(for: .milliseconds(100)) }
        try await Task.sleep(for: .seconds(1))
        for (i, n) in [(0, 1), (3, 4), (5, 150), (149, 150), (2, 600), (599, 600)] {
            let js = try await web.evaluateJavaScript("__revealDelay(\(i), \(n))") as? Double
            XCTAssertEqual(try XCTUnwrap(js), RevealTiming.delay(index: i, count: n), accuracy: 1e-9)
        }
        XCTAssertEqual(RevealTiming.total(count: 600), 0.55, accuracy: 1e-9, "a full page takes about half a second")
        XCTAssertEqual(RevealTiming.total(count: 150), 0.55, accuracy: 1e-9)
        XCTAssertEqual(RevealTiming.total(count: 1), RevealTiming.duration)
        XCTAssertLessThan(RevealTiming.total(count: 3), 0.35, "a few recited words do not wait out the whole stagger")
        let shown = wordRenderStates(page: page, snapshot: locating, database: db, showAll: true)
        let json = String(decoding: try JSONEncoder().encode(shown), as: UTF8.self)
        // Mid-animation steps cost: time 40 style passes with every word live.
        let ms = try await web.evaluateJavaScript("""
        window.__fadeManual = true; setWordStates(\(json));
        var t = performance.now(); for (var k = 0; k < 40; k++) __revealSeek(120 + k); (performance.now() - t) / 40
        """) as? Double
        // At rest nothing keeps a filter: any filter rasterises the glyphs and softens them.
        let left = try await web.evaluateJavaScript("__revealSeek(2000); document.querySelectorAll('.source [style*=\"filter\"]').length") as? Int
        XCTAssertEqual(left, 0)
        print("busiest page \(page): \(db.flatIndicesByPage[page]!.count) words, \(ms ?? -1) ms per animation step")
        XCTAssertLessThan(try XCTUnwrap(ms), 12, "one step of the animation stays well inside a frame")
    }

    private static func webViews(in view: NSView) -> [WKWebView] {
        (view as? WKWebView).map { [$0] } ?? view.subviews.flatMap { webViews(in: $0) }
    }

    private static func webView(in view: NSView) -> WKWebView? {
        if let web = view as? WKWebView { return web }
        return view.subviews.lazy.compactMap { webView(in: $0) }.first
    }
}

final class PageFitTests: XCTestCase {
    func testBarClearance() {
        // The text ends at least `clearance` above the bar's top on a typical window.
        XCTAssertGreaterThanOrEqual(PageFit.textToWindowBottom + PageFit.bottomInset, PageFit.barHeight + PageFit.clearance)
    }

    func testSpreadSpacingShrinksWithWidthAndStaysInRange() {
        XCTAssertEqual(PageFit.spreadSpacing(width: 420), 16)
        XCTAssertEqual(PageFit.spreadSpacing(width: 900), 22.5, accuracy: 0.01)
        XCTAssertEqual(PageFit.spreadSpacing(width: 3000), 40)
        XCTAssertLessThanOrEqual(PageFit.spreadSpacing(width: 1000), PageFit.spreadSpacing(width: 1400))
    }
}
