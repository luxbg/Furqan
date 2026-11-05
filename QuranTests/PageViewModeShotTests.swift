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

    private static func webView(in view: NSView) -> WKWebView? {
        if let web = view as? WKWebView { return web }
        return view.subviews.lazy.compactMap { webView(in: $0) }.first
    }
}
