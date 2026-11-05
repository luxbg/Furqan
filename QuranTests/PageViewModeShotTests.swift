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

    /// Hidden words get a line along the row that stops at each ayah marker and carries on after it.
    func testBlankLineBreaksAtAyahMarkers() async throws {
        let db = Q.database
        let page = 415
        var locating = TrackerSnapshot()
        locating.phase = .locating
        let url = try XCTUnwrap(QuranPageStore().svgURL(for: page))
        let states = wordRenderStates(page: page, snapshot: locating, database: db)
        let host = NSHostingView(rootView: MushafPageView(svgURL: url, wordStates: states).frame(width: 520, height: 760))
        host.frame = NSRect(x: 0, y: 0, width: 520, height: 760)
        host.layoutSubtreeIfNeeded()
        let web = try XCTUnwrap(Self.webView(in: host))
        for _ in 0..<100 where web.isLoading || web.url == nil { try await Task.sleep(for: .milliseconds(100)) }
        try await Task.sleep(for: .seconds(1))
        // Per row with a marker among hidden words: the lines on it, and how many overlap a marker.
        let js = """
        JSON.stringify(Array.from(new Set(Array.from(document.querySelectorAll('.blank-line')).map(r => r.parentNode))).map(line => {
            const lines = Array.from(line.querySelectorAll('.blank-line')).map(r => [+r.getAttribute('x'), +r.getAttribute('x') + +r.getAttribute('width')]);
            const marks = Array.from(line.querySelectorAll('[id^="md-aya-mark-"]')).map(m => { const b = m.getBBox(); return [b.x, b.x + b.width]; });
            const overlap = lines.filter(l => marks.some(m => l[0] < m[1] - 0.01 && l[1] > m[0] + 0.01)).length;
            const inside = marks.filter(m => lines.some(l => l[0] < m[0] && l[1] > m[1])).length;
            const ys = new Set(Array.from(line.querySelectorAll('.blank-line')).map(r => r.getAttribute('y')));
            return { segments: lines.length, marks: marks.length, overlap, ys: ys.size };
        }))
        """
        let result = try await web.evaluateJavaScript(js) as? String
        let rows = try JSONDecoder().decode([[String: Int]].self, from: Data(try XCTUnwrap(result).utf8))
        XCTAssertFalse(rows.isEmpty)
        XCTAssertTrue(rows.allSatisfy { $0["overlap"] == 0 }, "no line runs under a marker")
        XCTAssertTrue(rows.allSatisfy { $0["ys"] == 1 }, "one level per row")
        XCTAssertTrue(rows.contains { $0["marks"]! > 0 && $0["segments"]! >= 2 }, "a row with a marker in it splits")
    }

    private static func webView(in view: NSView) -> WKWebView? {
        if let web = view as? WKWebView { return web }
        return view.subviews.lazy.compactMap { webView(in: $0) }.first
    }
}
