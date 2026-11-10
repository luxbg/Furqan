import XCTest
import SwiftUI
import WebKit
@testable import Quran

/// Pixel parity of the native page against the web-view page: both draw the same pages and states at the same size, and the pictures
/// are compared. Writes old/new/diff PNGs and a summary to $QURAN_PARITY_OUT (default /tmp/q120-parity).
@MainActor
final class NativePageParityTests: XCTestCase {
    struct Case { var name: String; var page: Int; var size = CGSize(width: 520, height: 760); var align = MushafPageView.TextAlign.center; var states: [String: Int]? }

    static let out = URL(fileURLWithPath: ProcessInfo.processInfo.environment["QURAN_PARITY_OUT"] ?? "/tmp/q120-parity")

    /// `PageWeb.load` with the opener flag the app passes for pages 1 and 2.
    func loadOld(page: Int, states: [String: Int]? = nil, size: CGSize, align: MushafPageView.TextAlign) async throws -> WKWebView {
        let url = try XCTUnwrap(QuranPageStore().svgURL(for: page))
        let host = NSHostingView(rootView: MushafPageView(svgURL: url, isOpenerPage: page <= 2, textAlign: align, wordStates: states, accessibilityLabel: "").frame(width: size.width, height: size.height))
        host.frame = NSRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()
        let web = try XCTUnwrap(PageWeb.webViews(in: host).first)
        Self.retained.append(host)
        for _ in 0..<500 {
            let ready = try? await web.evaluateJavaScript("document.readyState === 'complete' && typeof setWordStates === 'function' && document.getElementById('crop-content').style.visibility === 'visible'") as? Bool
            if ready == true { return web }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw PageLoadError()
    }
    private static var retained: [NSView] = []

    func states() throws -> [String: Int] {
        var s = try PageWeb.midRecitation(page: 415).on
        let db = Q.database, flats = try XCTUnwrap(db.flatIndicesByPage[415])
        for (k, v) in [(30, 2), (31, 3), (32, 5), (40, 4), (41, 1)] { for id in db.slot(atFlatIndex: flats[k]).svgElementIds { s[id] = v } }
        return s
    }

    func cases() throws -> [Case] {
        let st = try states()
        var c: [Case] = [1, 2, 3, 17, 49, 50, 100, 201, 415, 440, 522, 604].map { Case(name: "p\($0)", page: $0) }
        c += [Case(name: "p415-states", page: 415, states: st), Case(name: "p415-states-narrow", page: 415, size: CGSize(width: 360, height: 700), states: st),
              Case(name: "p415-lead", page: 415, size: CGSize(width: 450, height: 760), align: .leading),
              Case(name: "p416-trail", page: 416, size: CGSize(width: 450, height: 760), align: .trailing),
              Case(name: "p1-lead", page: 1, size: CGSize(width: 450, height: 760), align: .leading),
              Case(name: "p2-trail", page: 2, size: CGSize(width: 450, height: 760), align: .trailing),
              Case(name: "p415-wide", page: 415, size: CGSize(width: 900, height: 600)),
              Case(name: "p17-small", page: 17, size: CGSize(width: 300, height: 420)), Case(name: "p2-small", page: 2, size: CGSize(width: 300, height: 420)),
              Case(name: "p522-tall", page: 522, size: CGSize(width: 420, height: 900), align: .leading), Case(name: "p523-tall", page: 523, size: CGSize(width: 420, height: 900), align: .trailing)]
        return c
    }

    /// Both pictures over one opaque background, as RGBA bytes.
    func flatten(_ rep: NSBitmapImageRep, _ w: Int, _ h: Int) -> [UInt8] {
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: 0.09, green: 0.086, blue: 0.082, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.draw(rep.cgImage!, in: CGRect(x: 0, y: 0, width: w, height: h))
        return Array(UnsafeBufferPointer(start: ctx.data!.assumingMemoryBound(to: UInt8.self), count: w * h * 4))
    }

    func png(_ px: [UInt8], _ w: Int, _ h: Int, _ name: String) throws {
        var px = px
        let ctx = px.withUnsafeMutableBytes { CGContext(data: $0.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)! }
        let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
        try rep.representation(using: .png, properties: [:])!.write(to: Self.out.appendingPathComponent(name))
    }

    func testParity() async throws {
        try FileManager.default.createDirectory(at: Self.out, withIntermediateDirectories: true)
        var summary = "case  size  differing% >64 (of inked px)  >16  worst-cell\n"
        for c in try cases() {
            let web = try await loadOld(page: c.page, states: c.states, size: c.size, align: c.align)
            let old = try await PageWeb.snapshot(web)
            let w = old.pixelsWide, h = old.pixelsHigh, scale = Double(w) / c.size.width
            _ = PageScenes.scene(page: c.page)
            let url = try XCTUnwrap(QuranPageStore().svgURL(for: c.page))
            _ = url
            let scene = try XCTUnwrap(PageScenes.scene(page: c.page))  // the canvas alone: the view layer over it is an AppKit view, which ImageRenderer cannot draw
            let renderer = ImageRenderer(content: PageCanvas(scene: scene, page: c.page, opener: c.page <= 2, align: c.align == .leading ? .xMin : c.align == .trailing ? .xMax : .xMid, states: c.states).frame(width: c.size.width, height: c.size.height))
            renderer.scale = scale
            let image = try XCTUnwrap(renderer.nsImage)
            let new = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(image.tiffRepresentation)))
            XCTAssertEqual(new.pixelsWide, w, c.name)
            let a = flatten(old, w, h), b = flatten(new, w, h)
            var diff = [UInt8](repeating: 0, count: w * h * 4), inked = 0, bad = 0, faint = 0
            let bgR: UInt8 = 23
            var cells = [Int](repeating: 0, count: 64)
            for i in 0..<(w * h) {
                let o = i * 4
                let ink = abs(Int(a[o]) - Int(bgR)) > 24 || abs(Int(b[o]) - Int(bgR)) > 24
                let d = max(abs(Int(a[o]) - Int(b[o])), abs(Int(a[o + 1]) - Int(b[o + 1])), abs(Int(a[o + 2]) - Int(b[o + 2])))
                if ink { inked += 1 }
                if d > 16 { faint += 1 }
                if d > 64 { bad += 1; cells[(i / w * 8 / h) * 8 + (i % w * 8 / w)] += 1; diff[o] = 255; diff[o + 3] = 255 } else { diff[o] = a[o] / 3; diff[o + 1] = a[o + 1] / 3; diff[o + 2] = a[o + 2] / 3; diff[o + 3] = 255 }
            }
            XCTAssertLessThan(Double(bad) / Double(max(inked, 1)), 0.002, "\(c.name): native page differs from the web page")
            let worst = cells.enumerated().max { $0.element < $1.element }!
            summary += String(format: "%@  %dx%d  %.2f%%  %.2f%%  cell(row %d,col %d)=%d px\n", c.name, Int(c.size.width), Int(c.size.height), 100 * Double(bad) / Double(max(inked, 1)), 100 * Double(faint) / Double(max(inked, 1)), worst.offset / 8, worst.offset % 8, worst.element)
            try png(a, w, h, "\(c.name)-old.png"); try png(b, w, h, "\(c.name)-new.png"); try png(diff, w, h, "\(c.name)-diff.png")
        }
        try summary.write(to: Self.out.appendingPathComponent("summary.txt"), atomically: true, encoding: .utf8)
        print(summary)
    }

    /// The page's own numbers (viewBoxes, boxes), from the web view and from `PageGeometry`.
    func testGeometryNumbers() async throws {
        var report = ""
        for (page, align, width): (Int, MushafPageView.TextAlign, CGFloat) in [(440, .center, 520), (416, .trailing, 450), (415, .leading, 450)] {
            let size = CGSize(width: width, height: 760)
            let web = try await loadOld(page: page, size: size, align: align)
            let js = try await web.evaluateJavaScript("""
            JSON.stringify({ crops: ['crop-surahNameHeader','crop-juzNameHeader','crop-content','crop-hizbMarker','crop-pageNumberFooter'].map(function(id) { var e = document.getElementById(id), r = e.getBoundingClientRect(); return [id, e.getAttribute('viewBox'), [r.x, r.y, r.width, r.height].map(function(v) { return Math.round(v * 100) / 100; }).join(' '), e.style.visibility]; }), rows: ['.header-row', '.content-row', '.footer-row', '.opener-text'].map(function(q) { var e = document.querySelector(q); if (!e) return q; var r = e.getBoundingClientRect(); return q + ' ' + [r.x, r.y, r.width, r.height].map(function(v) { return Math.round(v * 100) / 100; }).join(' '); }),
              frame: __frame, shifts: __lineShifts.length ? __lineShifts[__lineShifts.length - 1].shift : 0, textWidth: __page && __page.textWidth })
            """) as? String
            let scene = try XCTUnwrap(PageScenes.scene(page: page))
            let geo = PageGeometry(scene: scene, art: PageScenes.art, page: page, opener: page <= 2, align: align == .leading ? .xMin : align == .trailing ? .xMax : .xMid, size: size)
            func r(_ c: CGRect?) -> String { c.map { String(format: "%.2f %.2f %.2f %.2f", $0.minX, $0.minY, $0.width, $0.height) } ?? "-" }
            report += "== page \(page) \(align)\nweb: \(js ?? "")\nnative: surah vb \(r(geo.surah?.viewBox)) box \(r(geo.surah?.box)) | juz vb \(r(geo.juz?.viewBox)) box \(r(geo.juz?.box)) | content vb \(r(geo.content?.viewBox)) box \(r(geo.content?.box)) | hizb vb \(r(geo.hizb?.viewBox)) box \(r(geo.hizb?.box)) | footer vb \(r(geo.footer?.viewBox)) box \(r(geo.footer?.box)) | frame \(String(describing: geo.frame)) textWidth \(geo.textBox.width)\n"
        }
        try FileManager.default.createDirectory(at: Self.out, withIntermediateDirectories: true)
        try report.write(to: Self.out.appendingPathComponent("geometry.txt"), atomically: true, encoding: .utf8)
    }

    func testBBoxDebug() async throws {
        let web = try await PageWeb.load(page: 415)
        let scene = try XCTUnwrap(PageScenes.scene(page: 415))
        var out = ""
        for id in ["md-non-quranic-header-surah-name", "md-word-028", "md-line-01", "md-line-03", "md-surah-frame", "md-non-quranic-001", "md-aya-mark-006"] {
            let js = try await web.evaluateJavaScript("(function(){var e=document.getElementById('\(id)');if(!e)return 'none';var b=e.getBBox();return [b.x,b.y,b.width,b.height].join(' ')})()") as? String
            let b = scene.bbox(of: id)
            let loose = scene.groups[id].map { g in g.ops.reduce(CGRect.null) { $0.union(scene.ops[$1].path.boundingBoxOfPath.applying(scene.ops[$1].ctm.concatenating(g.ctm.inverted()))) } }
            out += "\(id)\n  web   \(js ?? "")\n  tight \(b.map { "\($0.minX) \($0.minY) \($0.width) \($0.height)" } ?? "-")\n  loose \(loose.map { "\($0.minX) \($0.minY) \($0.width) \($0.height)" } ?? "-")\n"
        }
        for page in [1, 2] {
            let web = try await loadOld(page: page, size: CGSize(width: 520, height: 760), align: .center)
            let js = try await web.evaluateJavaScript("Array.from(document.querySelectorAll('.source [id^=\"md-line-\"]')).map(function(l) { var b = l.getBBox(); return l.id + ' ' + l.getAttribute('transform') + ' bb ' + [b.y, b.height].map(function(v){return Math.round(v*100)/100}).join(' '); }).join('\\n')") as? String
            let sc = try XCTUnwrap(PageScenes.scene(page: page))
            let geo = PageGeometry(scene: sc, art: PageScenes.art, page: page, opener: true, align: .xMid, size: CGSize(width: 520, height: 760))
            out += "page \(page) web lines:\n\(js ?? "")\nnative shifts: " + sc.lines.map { "\($0) \(geo.lineShift[$0] ?? 0)" }.joined(separator: "; ") + "\n"
        }
        try out.write(to: Self.out.appendingPathComponent("bbox.txt"), atomically: true, encoding: .utf8)
    }

    /// Share of inked pixels differing by more than 64/255 (and 16/255) between two pictures.
    func compare(_ a: [UInt8], _ b: [UInt8]) -> (bad: Double, faint: Double) {
        var inked = 0, bad = 0, faint = 0
        for i in 0..<(a.count / 4) {
            let o = i * 4
            if abs(Int(a[o]) - 23) > 24 || abs(Int(b[o]) - 23) > 24 { inked += 1 }
            let d = max(abs(Int(a[o]) - Int(b[o])), abs(Int(a[o + 1]) - Int(b[o + 1])), abs(Int(a[o + 2]) - Int(b[o + 2])))
            if d > 64 { bad += 1 }
            if d > 16 { faint += 1 }
        }
        return (Double(bad) / Double(max(inked, 1)), Double(faint) / Double(max(inked, 1)))
    }

    /// The reveal animation, frame by frame: web page on a manual clock against the native page planned at the same instant.
    func testRevealParity() async throws {
        try FileManager.default.createDirectory(at: Self.out, withIntermediateDirectories: true)
        let mid = try PageWeb.midRecitation(page: 415)
        let scene = try XCTUnwrap(PageScenes.scene(page: 415))
        let size = CGSize(width: 520, height: 760)
        let transitions: [(String, [String: Int], [String: Int])] = [("eye-on", mid.off, mid.on), ("eye-off", mid.on, mid.off), ("recited", mid.off, mid.recited)]
        var summary = "transition  t(ms)  differing% >64  >16\n"
        for (name, old, new) in transitions {
            for ms in [40, 120, 200, 320] {
                let web = try await loadOld(page: 415, states: old, size: size, align: .center)
                try await PageWeb.useManualClock(web)
                try await PageWeb.setStates(web, new)
                _ = try await web.evaluateJavaScript("__seek(\(ms)); 0")
                let rep = try await PageWeb.snapshot(web)
                let w = rep.pixelsWide, h = rep.pixelsHigh
                let reveal = WordReveal.plan(old: old, new: new, now: 0, previous: WordReveal(), reduceMotion: false, has: { scene.groups[$0] != nil }, order: { scene.readingOrder(of: $0) })
                let r = ImageRenderer(content: PageCanvas(scene: scene, page: 415, states: new, reveal: reveal, now: Double(ms) / 1000).frame(width: size.width, height: size.height))
                r.scale = Double(w) / size.width
                let newRep = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(r.nsImage?.tiffRepresentation)))
                let a = flatten(rep, w, h), b = flatten(newRep, w, h)
                let c = compare(a, b)
                summary += String(format: "%@  %d  %.2f%%  %.2f%%\n", name, ms, 100 * c.bad, 100 * c.faint)
                try png(a, w, h, "reveal-\(name)-\(ms)-old.png"); try png(b, w, h, "reveal-\(name)-\(ms)-new.png")
            }
        }
        try summary.write(to: Self.out.appendingPathComponent("reveal-summary.txt"), atomically: true, encoding: .utf8)
    }

    /// Mistake rects (VoiceOver) and hit testing (taps): the web page's numbers against the native page's.
    func testMistakeRectsAndHitsMatchWeb() async throws {
        let st = try states()
        let size = CGSize(width: 520, height: 760)
        for (page, align) in [(415, MushafPageView.TextAlign.center), (415, .leading), (415, .trailing)] {
            let web = try await loadOld(page: page, states: st, size: size, align: align)
            let scene = try XCTUnwrap(PageScenes.scene(page: page))
            let geo = PageGeometry(scene: scene, art: PageScenes.art, page: page, opener: false, align: align == .leading ? .xMin : align == .trailing ? .xMax : .xMid, size: size, scale: 1)
            let spots = MistakeSpot.spots(scene: scene, geo: geo, states: st)
            let json = try await web.evaluateJavaScript("JSON.stringify(__redRects())") as? String
            let rects = try JSONDecoder().decode([WebRect].self, from: Data(try XCTUnwrap(json).utf8))
            XCTAssertEqual(Set(rects.map(\.id)), Set(spots.map(\.id)), "the same words are mistakes")
            XCTAssertFalse(spots.isEmpty)
            for r in rects {
                let s = try XCTUnwrap(spots.first { $0.id == r.id })
                XCTAssertEqual(s.rect.minX, r.x, accuracy: 0.6, r.id); XCTAssertEqual(s.rect.minY, r.y, accuracy: 0.6, r.id)
                XCTAssertEqual(s.rect.width, r.w, accuracy: 0.6, r.id); XCTAssertEqual(s.rect.height, r.h, accuracy: 0.6, r.id)
                // taps: the centre, a point just outside the word, and one far away
                for (dx, dy) in [(0.0, 0.0), (Double(r.w) / 2 + 2, 0), (60, 60)] {
                    let x = r.x + r.w / 2 + dx, y = r.y + r.h / 2 + dy
                    let hit = try await web.evaluateJavaScript("(function() { var h = __hitMistake(\(x), \(y)); return h ? h.id : null; })()") as? String
                    XCTAssertEqual(MistakeSpot.hit(spots, at: CGPoint(x: x, y: y))?.id, hit, "\(page) \(align) tap at \(x),\(y)")
                }
            }
        }
    }

    struct WebRect: Decodable { var id: String; var x: Double; var y: Double; var w: Double; var h: Double }
}

/// The native page's view layer: VoiceOver stops, keyboard, the tap hit test.
@MainActor
final class NativePageAccessTests: XCTestCase {
    func find<T: NSView>(_ type: T.Type, in v: NSView) -> T? { (v as? T) ?? v.subviews.lazy.compactMap { self.find(type, in: $0) }.first }

    func testOneKeyPerMistakeInReadingOrderAndPressOpensIt() async throws {
        let db = Q.database, flats = try XCTUnwrap(db.flatIndicesByPage[415])
        var st: [String: Int] = [:]
        for (k, v) in [(3, 2), (5, 3), (9, 2), (20, 2)] { for id in db.slot(atFlatIndex: flats[k]).svgElementIds { st[id] = v } }
        var taps: [(String, CGRect)] = []
        let url = try XCTUnwrap(QuranPageStore().svgURL(for: 415))
        let size = CGSize(width: 520, height: 760)
        let host = NSHostingView(rootView: NativeMushafPage(svgURL: url, wordStates: st,
            onMistakeTap: { id, rect, _ in taps.append((id, rect)); return true }, mistakeSpeech: { id in ("Wrong word", id) }).frame(width: size.width, height: size.height))
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }  // not close(): closing the last window quits the app under test
        for _ in 0..<200 where PageScenes.cached(page: 415) == nil || find(NativePageContainer.self, in: host)?.model.scene == nil { try await Task.sleep(for: .milliseconds(25)) }
        let container = try XCTUnwrap(find(NativePageContainer.self, in: host))
        host.layoutSubtreeIfNeeded()
        container.refreshAccessibility()
        let keys = container.access.words
        let spots = container.spots()
        XCTAssertEqual(Set(keys.map(\.wordID)), Set(spots.map(\.id)))
        XCTAssertEqual(keys.count, spots.count)
        let ordered = MistakeAccessLayer.readingOrder(spots.map { ($0.id, $0.rect) }).map(\.id)
        XCTAssertEqual(keys.map(\.wordID), ordered, "Tab order is reading order")
        let first = try XCTUnwrap(keys.first)
        XCTAssertEqual(first.accessibilityLabel(), "Wrong word")
        XCTAssertTrue(first.accessibilityPerformPress())
        XCTAssertEqual(taps.last?.0, first.wordID)
        // a click on the first word's centre goes to the page; one in the margin does not
        var handled: Bool?
        let centre = try XCTUnwrap(spots.first { $0.id == first.wordID }).rect
        NativePageRegistry.hitTestMistake(atWindowPoint: container.convert(CGPoint(x: centre.midX, y: centre.midY), to: nil)) { handled = $0 }
        XCTAssertEqual(handled, true)
        NativePageRegistry.hitTestMistake(atWindowPoint: container.convert(CGPoint(x: 2, y: 2), to: nil)) { handled = $0 }
        XCTAssertEqual(handled, false)
    }
}

/// A picture sequence of the eye reveal across a spread (pages 415 right, 416 left): the right page from the current line, then the left.
@MainActor
final class SpreadRevealSequenceTests: XCTestCase {
    func testWriteSequence() throws {
        let mid = try PageWeb.midRecitation(page: 415)
        let db = Q.database
        var hidden: [String: Int] = [:], ahead: [String: Int] = [:]
        for flat in try XCTUnwrap(db.flatIndicesByPage[416]) { for id in db.slot(atFlatIndex: flat).svgElementIds { hidden[id] = 1; ahead[id] = 6 } }
        let r = try XCTUnwrap(PageScenes.scene(page: 415)), l = try XCTUnwrap(PageScenes.scene(page: 416))
        let lead = WordReveal.leadIn(precedingAheadCounts: [mid.on.values.filter { $0 == 6 }.count])
        let rp = WordReveal.plan(old: mid.off, new: mid.on, now: 0, previous: WordReveal(), reduceMotion: false, has: { r.groups[$0] != nil }, order: { r.readingOrder(of: $0) })
        let lp = WordReveal.plan(old: hidden, new: ahead, now: 0, previous: WordReveal(), reduceMotion: false, leadIn: lead, has: { l.groups[$0] != nil }, order: { l.readingOrder(of: $0) })
        let times = [0.0, 0.1, 0.2, 0.3, 0.4, 0.5, 0.6, 0.75, 0.95]
        let size = CGSize(width: 330, height: 560)
        var frames: [CGImage] = []
        for t in times {
            let view = HStack(spacing: 0) {
                PageCanvas(scene: l, page: 416, states: ahead, reveal: lp, now: t, memo: GeometryMemo()).frame(width: size.width, height: size.height)
                PageCanvas(scene: r, page: 415, states: mid.on, reveal: rp, now: t, memo: GeometryMemo()).frame(width: size.width, height: size.height)
            }.background(Color(hex: "242322"))
            let renderer = ImageRenderer(content: view); renderer.scale = 1
            frames.append(try XCTUnwrap(renderer.cgImage))
        }
        let cols = 3, rows = 3, w = Int(size.width) * 2, h = Int(size.height)
        let ctx = CGContext(data: nil, width: w * cols, height: h * rows, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        for (i, f) in frames.enumerated() { ctx.draw(f, in: CGRect(x: (i % cols) * w, y: (rows - 1 - i / cols) * h, width: w, height: h)) }
        let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
        try FileManager.default.createDirectory(at: NativePageParityTests.out, withIntermediateDirectories: true)
        try rep.representation(using: .png, properties: [:])!.write(to: NativePageParityTests.out.appendingPathComponent("spread-reveal-sequence.png"))
    }
}
