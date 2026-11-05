import XCTest
import SwiftUI
import WebKit
@testable import Quran

/// Offscreen page helpers: a real `MushafPageView` in a web view that never sits in a window.
struct PageLoadError: Error, CustomStringConvertible { var description: String { "the page did not finish loading within 10 s" } }

@MainActor
enum PageWeb {
    static func load(page: Int, states: [String: Int]? = nil, size: CGSize = CGSize(width: 520, height: 760), label: String = "") async throws -> WKWebView {
        let url = try XCTUnwrap(QuranPageStore().svgURL(for: page))
        let host = NSHostingView(rootView: MushafPageView(svgURL: url, wordStates: states, accessibilityLabel: label).frame(width: size.width, height: size.height))
        host.frame = NSRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()
        let web = try XCTUnwrap(webViews(in: host).first)
        retained.append(host)
        // Ready signal: the page's own script has run to the end (it defines setWordStates last) and the crop is laid out.
        for _ in 0..<500 {
            let ready = try? await web.evaluateJavaScript("document.readyState === 'complete' && typeof setWordStates === 'function' && document.getElementById('crop-content').style.visibility === 'visible'") as? Bool
            if ready == true { return web }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw PageLoadError()  // a page that never loads must fail the tests, not skip them
    }
    /// Keeps the hosting views alive for the test run.
    private static var retained: [NSView] = []

    static func webViews(in view: NSView) -> [WKWebView] {
        (view as? WKWebView).map { [$0] } ?? view.subviews.flatMap { webViews(in: $0) }
    }

    /// Steps the page's clock by hand: `seek(ms)` draws the animation `ms` after the last `setWordStates`.
    static func useManualClock(_ web: WKWebView) async throws {
        _ = try await web.evaluateJavaScript("""
        window.__manualNow = 0; __clock = function() { return window.__manualNow; }; __autoRun = false;
        function __seek(ms) { window.__manualNow = ms; __step(); } 0
        """)
    }

    /// `restartClock`: the animation starts at 0 ms on the manual clock; pass false to change course at the current instant.
    static func setStates(_ web: WKWebView, _ states: [String: Int], restartClock: Bool = true) async throws {
        if restartClock { _ = try await web.evaluateJavaScript("window.__manualNow = window.__manualNow === undefined ? undefined : 0; 0") }
        let json = String(decoding: try JSONEncoder().encode(states), as: UTF8.self)
        _ = try await web.evaluateJavaScript("setWordStates(\(json)); 0")
    }

    static func number(_ web: WKWebView, _ js: String) async throws -> Double {
        let value = try await web.evaluateJavaScript(js) as? Double
        return try XCTUnwrap(value)
    }

    /// The web view's picture once the page has painted what was last asked of it.
    static func snapshot(_ web: WKWebView) async throws -> NSBitmapImageRep {
        _ = try await web.evaluateJavaScript("document.body.offsetHeight")  // forces the page's pending style and layout through
        let image = try await web.takeSnapshot(configuration: WKSnapshotConfiguration())
        return try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(image.tiffRepresentation)))
    }

    static func midRecitation(page: Int = 415) throws -> (off: [String: Int], on: [String: Int], recited: [String: Int], flats: [Int]) {
        let db = Q.database
        let flats = try XCTUnwrap(db.flatIndicesByPage[page])
        var snapshot = TrackerSnapshot()
        snapshot.phase = .tracking
        snapshot.bound = flats[0]
        snapshot.currentWord = flats[22]
        for (i, flat) in flats[..<22].enumerated() { snapshot.statuses[flat] = [3, 11].contains(i) ? .correctAfterMistake : .correct }
        var next = snapshot
        next.statuses[flats[22]] = .correct
        next.statuses[flats[23]] = .correct
        next.currentWord = flats[23]
        return (wordRenderStates(page: page, snapshot: snapshot, database: db),
                wordRenderStates(page: page, snapshot: snapshot, database: db, showAll: true),
                wordRenderStates(page: page, snapshot: next, database: db), flats)
    }
}

/// The page's reveal animation and its page-level behaviour, headless and always run.
@MainActor
final class PageRevealTests: XCTestCase {
    func testRevealDelayMatchesSwiftAndTotalsHalfASecond() async throws {
        let web = try await PageWeb.load(page: 415)
        for (i, n) in [(0, 1), (3, 4), (5, 150), (149, 150), (2, 600), (599, 600)] {
            let js = try await PageWeb.number(web, "__revealDelay(\(i), \(n))")
            XCTAssertEqual(js, RevealTiming.delay(index: i, count: n), accuracy: 1e-9)
        }
        XCTAssertEqual(RevealTiming.total(count: 600), 0.55, accuracy: 1e-9)
        XCTAssertEqual(RevealTiming.total(count: 150), 0.55, accuracy: 1e-9)
        XCTAssertEqual(RevealTiming.total(count: 1), RevealTiming.duration)
        XCTAssertLessThan(RevealTiming.total(count: 3), 0.35, "a few recited words do not wait out the whole stagger")
    }

    func testNoFilterLeftAtRestAndStepIsCheapOnTheBusiestPage() async throws {
        let db = Q.database
        let page = try XCTUnwrap(db.flatIndicesByPage.max { $0.value.count < $1.value.count }?.key)
        var locating = TrackerSnapshot()
        locating.phase = .locating
        let web = try await PageWeb.load(page: page, states: wordRenderStates(page: page, snapshot: locating, database: db))
        try await PageWeb.useManualClock(web)
        try await PageWeb.setStates(web, wordRenderStates(page: page, snapshot: locating, database: db, showAll: true))
        let perStep = try await PageWeb.number(web, "var t = performance.now(); for (var k = 0; k < 40; k++) __seek(100 + k * 8); (performance.now() - t) / 40")
        print("busiest page \(page): \(db.flatIndicesByPage[page]!.count) words, \(perStep) ms per animation step")
        XCTAssertLessThan(perStep, 5, "one step stays well inside a frame")
        _ = try await PageWeb.number(web, "__seek(5000); 0")
        let left = try await PageWeb.number(web, "document.querySelectorAll('.source [style*=\"filter\"]').length")
        XCTAssertEqual(left, 0, "no word keeps a filter at rest: it would soften the glyphs")
    }

    /// Toggling the eye mid-reveal continues from where each word is: no jump to full opacity.
    func testEyeToggledMidRevealContinuesFromCurrentValue() async throws {
        let (off, on, _, _) = try PageWeb.midRecitation()
        let web = try await PageWeb.load(page: 415, states: off)
        try await PageWeb.useManualClock(web)
        try await PageWeb.setStates(web, on)
        _ = try await PageWeb.number(web, "__seek(150); 0")
        let first = try await web.evaluateJavaScript("Object.keys(__items).sort(function(a, b) { return __items[a].delay - __items[b].delay; })[0]") as? String
        let id = try XCTUnwrap(first)
        let mid = try await PageWeb.number(web, "parseFloat(document.getElementById('\(id)').style.opacity)")
        XCTAssertGreaterThan(mid, 0.3)
        XCTAssertLessThan(mid, 1)
        try await PageWeb.setStates(web, off, restartClock: false)  // the clock stays at 150: this is the same instant
        let after = try await PageWeb.number(web, "parseFloat(document.getElementById('\(id)').style.opacity)")
        XCTAssertEqual(after, mid, accuracy: 0.02, "starts from where it was")
        _ = try await PageWeb.number(web, "__seek(150 + 75); 0")
        let later = try await PageWeb.number(web, "parseFloat(document.getElementById('\(id)').style.opacity)")
        XCTAssertLessThan(later, mid, "and keeps going down")
    }

    /// A live mistake is a hidden glyph with an underline: nothing to fade, so no animation, only the underline appears.
    func testLiveMistakeHasNoRevealButItsUnderline() async throws {
        let db = Q.database
        var snapshot = TrackerSnapshot()
        snapshot.phase = .tracking
        let flats = try XCTUnwrap(db.flatIndicesByPage[415])
        snapshot.bound = flats[0]
        let hidden = wordRenderStates(page: 415, snapshot: snapshot, database: db)
        snapshot.statuses[flats[5]] = .mistakeLive
        let marked = wordRenderStates(page: 415, snapshot: snapshot, database: db)
        let id = db.slot(atFlatIndex: flats[5]).svgElementIds[0]
        XCTAssertEqual(marked[id], WordRenderState.underlined.rawValue)
        let web = try await PageWeb.load(page: 415, states: hidden)
        try await PageWeb.useManualClock(web)
        try await PageWeb.setStates(web, marked)
        let items = try await PageWeb.number(web, "Object.keys(__items).length")
        let underline = try await PageWeb.number(web, "document.querySelectorAll('[id$=\"-underline\"]').length")
        XCTAssertEqual(items, 0)
        XCTAssertEqual(underline, 1)
        // With the eye on it is a red word, so it fades in with the others.
        let shown = wordRenderStates(page: 415, snapshot: snapshot, database: db, showAll: true)
        XCTAssertEqual(shown[id], WordRenderState.red.rawValue)
        try await PageWeb.setStates(web, shown)
        let fading = try await PageWeb.number(web, "__items['\(id)'] ? 1 : 0")
        XCTAssertEqual(fading, 1)
    }

    /// An id the page does not have must not stop the rest of an update.
    func testUnknownIdDoesNotDropTheUpdate() async throws {
        let (off, on, _, _) = try PageWeb.midRecitation()
        let web = try await PageWeb.load(page: 415, states: off)
        try await PageWeb.useManualClock(web)
        var withGhost = on
        withGhost["no-such-glyph"] = WordRenderState.ahead.rawValue
        try await PageWeb.setStates(web, withGhost)
        let animating = try await PageWeb.number(web, "Object.keys(__items).length")
        XCTAssertGreaterThan(animating, 10)
    }

    func testPageHasAnAccessibilityLabel() async throws {
        let web = try await PageWeb.load(page: 415, label: "Quran page 415")
        XCTAssertEqual(web.accessibilityLabel(), "Quran page 415")
    }

    func testPageLabelIsLocalised() {
        let en = String(localized: "Quran page \(415)", bundle: AppLanguage.english.bundle, locale: AppLanguage.english.locale)
        let ar = String(localized: "Quran page \(415)", bundle: AppLanguage.arabic.bundle, locale: AppLanguage.arabic.locale)
        XCTAssertEqual(en, "Quran page 415")
        XCTAssertTrue(ar.contains("415") && ar != en, ar)
    }
}

/// Room for the bar and the gap between pages, checked on real renders at several window sizes.
@MainActor
final class PageFitRenderTests: XCTestCase {
    func testBarClearsTextAtSeveralWindowSizes() async throws {
        for size in [CGSize(width: 1512, height: 912), CGSize(width: 1100, height: 760), CGSize(width: 1300, height: 1000), CGSize(width: 1800, height: 1100), CGSize(width: 900, height: 700)] {
            let inset = PageFit.bottomInset(windowHeight: size.height)
            let viewSize = CGSize(width: (size.width - PageFit.spreadSpacing(width: size.width)) / 2, height: size.height - inset)
            let web = try await PageWeb.load(page: 415, size: viewSize)
            let rep = try await PageWeb.snapshot(web)
            let scale = CGFloat(rep.pixelsHigh) / viewSize.height
            // Last text row: the lowest near-white pixel above the frame's bottom edge (the page number sits below it).
            let px = try XCTUnwrap(rep.bitmapData)
            let bpp = rep.bitsPerPixel / 8, rowBytes = rep.bytesPerRow
            func at(_ x: Int, _ y: Int) -> (r: Int, g: Int, b: Int, a: Int) {
                let p = px + y * rowBytes + x * bpp
                return (Int(p[0]), Int(p[1]), Int(p[2]), bpp > 3 ? Int(p[3]) : 255)
            }
            func isGold(_ x: Int, _ y: Int) -> Bool { let c = at(x, y); return c.a > 128 && c.r > 140 && c.b < 115 && c.r - c.b > 60 }
            func isText(_ x: Int, _ y: Int) -> Bool { let c = at(x, y); return c.a > 230 && c.r > 230 && c.g > 230 && c.b > 230 }
            var frameBottom = 0
            search: for y in stride(from: rep.pixelsHigh - 1, through: 0, by: -1) {
                for x in stride(from: 0, to: rep.pixelsWide, by: 3) where isGold(x, y) { frameBottom = y; break search }
            }
            var textBottom = 0
            search: for y in stride(from: frameBottom - 6, through: 0, by: -1) {
                for x in 0..<rep.pixelsWide where isText(x, y) { textBottom = y; break search }
            }
            XCTAssertGreaterThan(textBottom, 0, "found text at \(size)")
            let belowText = (viewSize.height - CGFloat(textBottom) / scale) + inset
            print("fit \(size): inset \(inset), text ends \(belowText) above window bottom, bar \(PageFit.barHeight)")
            XCTAssertGreaterThanOrEqual(belowText, PageFit.barHeight, "text clears the bar at \(size): \(belowText) vs \(PageFit.barHeight)")
        }
    }

    func testInsetIsDerivedFromTheBarAndShrinksWithTallerWindows() {
        XCTAssertEqual(PageFit.barHeight, RecordingPill.height + RecitationControlBar.bottomPadding)
        XCTAssertGreaterThan(PageFit.bottomInset(windowHeight: 700), PageFit.bottomInset(windowHeight: 1100))
        XCTAssertGreaterThanOrEqual(PageFit.bottomInset(windowHeight: 3000), 0)
        XCTAssertEqual(PageFit.spreadSpacing(width: 420), 16)
        XCTAssertEqual(PageFit.spreadSpacing(width: 900), 22.5, accuracy: 0.01)
        XCTAssertEqual(PageFit.spreadSpacing(width: 3000), 40)
        XCTAssertLessThanOrEqual(PageFit.spreadSpacing(width: 1000), PageFit.spreadSpacing(width: 1400))
    }
}

/// Review pictures, written only when QURAN_SHOT_DIR is set (they are not checks).
@MainActor
final class PagePictureTests: XCTestCase {
    private func dir() throws -> String {
        guard let dir = ProcessInfo.processInfo.environment["QURAN_SHOT_DIR"] else { throw XCTSkip("set QURAN_SHOT_DIR to write pictures") }
        return dir
    }

    private func write(_ rep: NSBitmapImageRep, _ path: String) throws {
        try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: path))
    }

    func testWritePagePictures() async throws {
        let dir = try dir()
        let (off, on, _, _) = try PageWeb.midRecitation()
        for (name, states) in [("eye-off", off), ("eye-on", on)] {
            let web = try await PageWeb.load(page: 415, states: states)
            try write(try await PageWeb.snapshot(web), "\(dir)/\(name).png")
        }
    }

    /// The reveal frozen at steps: eye on over the full 0.55 s, eye off over 0.15 s, a recited word over 0.24 s.
    func testWriteTransitionFrames() async throws {
        let dir = try dir()
        let (off, on, recited, _) = try PageWeb.midRecitation()
        let web = try await PageWeb.load(page: 415, states: off)
        try await PageWeb.useManualClock(web)
        for (name, target, times) in [("fade-in", on, [0, 75, 150, 225, 300, 375, 450, 550]), ("fade-out", off, [0, 50, 100, 150]), ("recite", recited, [0, 40, 80, 120, 160, 200, 240])] {
            try await PageWeb.setStates(web, target)
            for (n, ms) in times.enumerated() {
                _ = try await PageWeb.number(web, "__seek(\(ms)); 0")
                try write(try await PageWeb.snapshot(web), "\(dir)/\(name)-\(n).png")
            }
            _ = try await PageWeb.number(web, "__seek(5000); 0")
        }
    }

    /// A spread at window sizes, with the bar's footprint drawn: how much of the window the pages use.
    func testWriteSizingPictures() async throws {
        let dir = try dir()
        let tag = ProcessInfo.processInfo.environment["QURAN_SHOT_TAG"] ?? "after"
        for (name, size) in [("typical", CGSize(width: 1512, height: 912)), ("small", CGSize(width: 900, height: 760)), ("narrow", CGSize(width: 420, height: 760))] {
            let single = size.width < 700
            let pages = single ? [415] : [416, 415]
            let spacing = single ? 0 : (tag == "before" ? min(106, max(24, size.width * 0.07)) : PageFit.spreadSpacing(width: size.width))
            let inset = tag == "before" ? 0 : PageFit.bottomInset(windowHeight: size.height)
            let each = CGSize(width: (size.width - spacing * CGFloat(pages.count - 1)) / CGFloat(pages.count), height: size.height - inset)
            let canvas = NSImage(size: size)
            canvas.lockFocus()
            NSColor(red: 0.141, green: 0.137, blue: 0.133, alpha: 1).setFill()
            NSRect(origin: .zero, size: size).fill()
            for (i, page) in pages.enumerated() {
                let web = try await PageWeb.load(page: page, size: each)
                let rep = try await PageWeb.snapshot(web)
                let image = NSImage(size: each); image.addRepresentation(rep)
                image.draw(in: NSRect(x: CGFloat(i) * (each.width + spacing), y: inset, width: each.width, height: each.height))
            }
            NSColor(red: 0.17, green: 0.17, blue: 0.16, alpha: 0.96).setFill()
            NSBezierPath(roundedRect: NSRect(x: size.width / 2 - 150, y: RecitationControlBar.bottomPadding, width: 300, height: RecordingPill.height), xRadius: 38, yRadius: 38).fill()
            canvas.unlockFocus()
            try write(try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(canvas.tiffRepresentation))), "\(dir)/size-\(tag)-\(name).png")
        }
    }
}
