import XCTest
import SwiftUI
import WebKit
@testable import Quran

/// Loads a real mushaf page with one red word and checks the page still renders and the word's hit box is where it is drawn.
@MainActor
final class MistakeTapHitTests: XCTestCase {
    func testRedWordHitBoxMatchesDrawnWord() async throws {
        let svg = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("MushafPages/003.svg")
        let redID = "md-word-005"
        let size = CGSize(width: 700, height: 1000)
        let tapped = expectation(description: "onMistakeTap")
        var tappedRect = CGRect.zero, tappedID = ""
        let host = NSHostingView(rootView: MushafPageView(svgURL: svg, mistakeIDs: [redID], onMistakeTap: { id, rect, _ in
            tappedID = id; tappedRect = rect; tapped.fulfill()
        }).frame(width: size.width, height: size.height))
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        window.orderFront(nil)

        func find(_ v: NSView) -> WKWebView? { v as? WKWebView ?? v.subviews.lazy.compactMap(find).first }
        var found: WKWebView?
        for _ in 0..<50 where found == nil {
            host.layoutSubtreeIfNeeded()
            found = find(host)
            if found == nil { try await Task.sleep(nanoseconds: 100_000_000) }
        }
        let web = try XCTUnwrap(found)
        try await Task.sleep(nanoseconds: 2_500_000_000)

        // The page renders: the shared crop has its viewBox, and the hit test function exists.
        let ready = try await web.evaluateJavaScript("typeof __hitMistake === 'function' && !!document.getElementById('crop-content').getAttribute('viewBox')") as? Bool
        XCTAssertEqual(ready, true, "page script did not run")

        let image = try await web.takeSnapshot(configuration: WKSnapshotConfiguration())
        let rep = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(image.tiffRepresentation)))
        let scale = Double(rep.pixelsWide) / Double(web.bounds.width)
        func isRed(_ x: Int, _ y: Int) -> Bool {
            guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { return false }
            return c.redComponent > 0.7 && c.greenComponent < 0.4 && c.blueComponent < 0.4 && c.alphaComponent > 0.5
        }
        // Where red ink actually is.
        var minX = Int.max, maxX = 0, minY = Int.max, maxY = 0, redCount = 0
        for y in stride(from: 0, to: rep.pixelsHigh, by: 2) {
            for x in stride(from: 0, to: rep.pixelsWide, by: 2) where isRed(x, y) {
                redCount += 1; minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
            }
        }
        XCTAssertGreaterThan(redCount, 5, "no red word drawn")

        // Hit box from the page's own hit test, probed at the centre of the drawn red ink.
        let cx = Double(minX + maxX) / 2 / scale, cy = Double(minY + maxY) / 2 / scale
        let hit = try await web.evaluateJavaScript("__hitMistake(\(cx), \(cy))") as? [String: Any]
        XCTAssertEqual(hit?["id"] as? String, redID, "no hit on the red word's centre")
        let x = try XCTUnwrap(hit?["x"] as? Double), y = try XCTUnwrap(hit?["y"] as? Double)
        let w = try XCTUnwrap(hit?["w"] as? Double), h = try XCTUnwrap(hit?["h"] as? Double)
        // Box contains all the red ink (within a couple of px) and isn't absurdly bigger.
        XCTAssertLessThanOrEqual(x, Double(minX) / scale + 2)
        XCTAssertLessThanOrEqual(y, Double(minY) / scale + 2)
        XCTAssertGreaterThanOrEqual(x + w, Double(maxX) / scale - 2)
        XCTAssertGreaterThanOrEqual(y + h, Double(maxY) / scale - 2)
        XCTAssertLessThan(w, Double(maxX - minX) / scale * 1.6 + 10)
        // Native path: the overlay's tap -> page lookup -> onMistakeTap callback with a rect around the word.
        let windowPoint = web.convert(CGPoint(x: cx, y: cy), to: nil)
        MushafPageView.hitTestMistake(atWindowPoint: windowPoint) { XCTAssertTrue($0) }
        await fulfillment(of: [tapped], timeout: 3)
        XCTAssertEqual(tappedID, redID)
        XCTAssertTrue(tappedRect.insetBy(dx: -3, dy: -3).contains(CGPoint(x: cx, y: cy)))
        var missed = false
        let missDone = expectation(description: "miss")
        MushafPageView.hitTestMistake(atWindowPoint: web.convert(CGPoint(x: 5, y: 5), to: nil)) { missed = !$0; missDone.fulfill() }
        await fulfillment(of: [missDone], timeout: 3)
        XCTAssertTrue(missed)

        // Far from the word: no hit.
        let miss = try await web.evaluateJavaScript("__hitMistake(5, 5)")
        XCTAssertTrue(miss is NSNull || miss == nil)
    }
}
