#if os(macOS)
import XCTest
import SwiftUI
@testable import Quran

/// The page draws: ink where the header, text, frame and page number are, on a regular page and an opener.
@MainActor
final class NativePageDrawTests: XCTestCase {
    func ink(_ rep: NSBitmapImageRep, _ r: CGRect) -> Int {
        var n = 0
        for y in Int(r.minY * 2)..<Int(r.maxY * 2) { for x in Int(r.minX * 2)..<Int(r.maxX * 2) where (rep.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.5 { n += 1 } }
        return n
    }

    func testRegularPageHasInkInHeaderTextAndFooter() throws {
        let size = CGSize(width: 520, height: 760)
        let rep = try PageStates.picture(page: 415, size: size, align: .center)
        XCTAssertGreaterThan(ink(rep, CGRect(x: 40, y: 2, width: 440, height: 26)), 200, "header")
        XCTAssertGreaterThan(ink(rep, CGRect(x: 60, y: 100, width: 400, height: 600)), 20_000, "text")
        XCTAssertGreaterThan(ink(rep, CGRect(x: 240, y: 740, width: 40, height: 18)), 50, "page number")
        XCTAssertEqual(ink(rep, CGRect(x: 0, y: 380, width: 8, height: 20)), 0, "nothing outside the frame")
    }

    func testOpenerPageHasNoHeaderAndAStateChangesTheDrawing() throws {
        let size = CGSize(width: 520, height: 760)
        let rep = try PageStates.picture(page: 1, size: size, align: .center)
        XCTAssertEqual(ink(rep, CGRect(x: 0, y: 0, width: 520, height: 25)), 0, "no header on page 1")
        XCTAssertGreaterThan(ink(rep, CGRect(x: 60, y: 200, width: 400, height: 400)), 5_000)
        let mid = try PageStates.midRecitation(page: 415)
        let off = try PageStates.picture(page: 415, size: size, align: .center, states: mid.off), on = try PageStates.picture(page: 415, size: size, align: .center, states: mid.on)
        XCTAssertGreaterThan(ink(on, CGRect(x: 60, y: 100, width: 400, height: 600)), ink(off, CGRect(x: 60, y: 100, width: 400, height: 600)), "the eye shows the masked words")
    }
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
        // with keys the page is a Tab stop; with none (not tappable, or no mistakes) it is not
        XCTAssertTrue(container.canBecomeKeyView)
        container.mistakeSpeech = nil
        container.refreshAccessibility()
        XCTAssertTrue(container.access.words.isEmpty)
        XCTAssertFalse(container.canBecomeKeyView); XCTAssertFalse(container.acceptsFirstResponder)
    }
}

/// Accessibility of the native page: its label, and where keyboard focus goes when the last key goes away.
@MainActor
final class NativePageA11yTests: XCTestCase {
    private func hosted(states: [String: Int]) async throws -> (NSHostingView<AnyView>, NSWindow, NativePageContainer) {
        let size = CGSize(width: 520, height: 760)
        let url = try XCTUnwrap(QuranPageStore().svgURL(for: 415))
        let page = NativeMushafPage(svgURL: url, wordStates: states, accessibilityLabel: "Quran page 415", mistakeSpeech: { ("Wrong word", $0) }).frame(width: size.width, height: size.height)
        let host = NSHostingView(rootView: AnyView(page))
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        window.orderFrontRegardless()
        func find(_ v: NSView) -> NativePageContainer? { (v as? NativePageContainer) ?? v.subviews.lazy.compactMap(find).first }
        for _ in 0..<200 where PageScenes.cached(page: 415) == nil || find(host)?.model.scene == nil { try await Task.sleep(for: .milliseconds(25)) }
        host.layoutSubtreeIfNeeded()
        let container = try XCTUnwrap(find(host))
        container.refreshAccessibility()
        return (host, window, container)
    }

    private func mistakeStates() throws -> [String: Int] {
        let db = Q.database, flats = try XCTUnwrap(db.flatIndicesByPage[415])
        var st: [String: Int] = [:]
        for k in [3, 9] { for id in db.slot(atFlatIndex: flats[k]).svgElementIds { st[id] = 2 } }
        return st
    }

    /// The page's "Quran page N" label is still on the page's element once the mistake keys are inside it.
    func testPageLabelSurvivesItsKeys() async throws {
        let (host, window, container) = try await hosted(states: mistakeStates())
        defer { window.orderOut(nil) }
        XCTAssertFalse(container.access.words.isEmpty)
        func labels(_ e: Any, _ depth: Int = 0) -> [String] {
            guard depth < 12 else { return [] }
            let l = ((e as? NSObject)?.value(forKey: "accessibilityLabel") as? String).map { [$0] } ?? []
            let kids = ((e as? NSObject)?.value(forKey: "accessibilityChildren") as? [Any]) ?? []
            return l + kids.flatMap { labels($0, depth + 1) }
        }
        XCTAssertTrue(labels(host).contains("Quran page 415"), "labels: \(labels(host))")
    }

    /// When the last key goes away while it has focus, focus lands on the page, not on the window.
    func testFocusStaysOnThePageWhenTheLastKeyGoes() async throws {
        let (_, window, container) = try await hosted(states: mistakeStates())
        defer { window.orderOut(nil) }
        XCTAssertTrue(window.makeFirstResponder(container.access.words[0]))
        container.mistakeSpeech = nil
        container.refreshAccessibility()
        XCTAssertTrue(container.access.words.isEmpty)
        XCTAssertTrue(window.firstResponder === container, "focus is on the page, not dropped to the window")
        XCTAssertFalse(container.canBecomeKeyView, "and Tab does not stop on a page with no keys")
    }

    /// A page with no mistakes does no geometry work and has no keys.
    func testNoMistakesNoSpots() async throws {
        let (_, window, container) = try await hosted(states: [:])
        defer { window.orderOut(nil) }
        XCTAssertTrue(container.spots().isEmpty)
        XCTAssertTrue(container.access.words.isEmpty)
    }

    // The popover tests the web page once had, on the native page.

    private func states(_ id: String, _ state: Int) -> [String: Int] { [id: state] }
    private func firstWordID(page: Int = 415, at k: Int = 5) throws -> String {
        try XCTUnwrap(Q.database.slot(atFlatIndex: try XCTUnwrap(Q.database.flatIndicesByPage[page])[k]).svgElementIds.first)
    }

    /// Red and underlined words answer a tap (a mistake with the eye on or off); current, masked, ahead, marked-correct and plain ones do not.
    func testOnlyRedWordsAreHit() async throws {
        let id = try firstWordID()
        let (_, window, c) = try await hosted(states: states(id, 2))
        defer { window.orderOut(nil) }
        func hitsWord() -> Bool {
            guard let r = c.spots().first(where: { $0.id == id })?.rect else { return false }
            return MistakeSpot.hit(c.spots(), at: CGPoint(x: r.midX, y: r.midY))?.id == id
        }
        XCTAssertTrue(hitsWord(), "red")
        for (state, name) in [(3, "underlined (eye off)"), (7, "marked correct (Undo from the page)")] { c.model.states = states(id, state); XCTAssertTrue(hitsWord(), name) }
        for state in [WordRenderState.masked, .ahead] {
            c.model.states = states(id, state.rawValue)
            XCTAssertTrue(c.spots().isEmpty, "\(state) must not be tappable")
        }
        for state in [WordRenderState.visible, .current] {  // read words answer a tap too: it shows what was heard
            c.model.states = states(id, state.rawValue)
            XCTAssertTrue(hitsWord(), "\(state)")
        }
    }

    /// A new page, through the real update path, clears the old page's controls and ignores a lookup in flight.
    func testPageChangeClearsControls() async throws {
        let (host, window, c) = try await hosted(states: try mistakeStates())
        defer { window.orderOut(nil) }
        XCTAssertFalse(c.access.words.isEmpty)
        c.refreshAccessibility()  // a lookup in flight...
        let next = try XCTUnwrap(QuranPageStore().svgURL(for: 416))
        host.rootView = AnyView(NativeMushafPage(svgURL: next, wordStates: [:], accessibilityLabel: "Quran page 416", mistakeSpeech: { ("t", $0) }).frame(width: 520, height: 760))
        host.layoutSubtreeIfNeeded()  // ...the page changes through updateNSView
        for _ in 0..<100 where !c.access.words.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(c.access.words.isEmpty, "the old page's keys are gone")
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertTrue(c.access.words.isEmpty, "and nothing late brings them back")
    }

    /// Existing keys announce the current speech (a language change), not the one they were made with.
    func testSpeechFollowsTheCurrentClosure() async throws {
        let (_, window, c) = try await hosted(states: try mistakeStates())
        defer { window.orderOut(nil) }
        let key = try XCTUnwrap(c.access.words.first)
        XCTAssertEqual(key.accessibilityLabel(), "Wrong word")
        c.mistakeSpeech = { _ in ("كلمة خاطئة", "B") }
        c.refreshAccessibility()
        XCTAssertTrue(c.access.words.first === key, "the view is reused")
        XCTAssertEqual(key.accessibilityLabel(), "كلمة خاطئة")
        XCTAssertEqual(key.accessibilityValue() as? String, "B")
    }

    /// Not tappable (no session, overlay open, page off screen): no keys at all, same as the mouse, even with red words on the page.
    func testNoElementsWhenNotTappable() async throws {
        let (host, window, c) = try await hosted(states: try mistakeStates())
        defer { window.orderOut(nil) }
        XCTAssertFalse(c.access.words.isEmpty)
        let url = try XCTUnwrap(QuranPageStore().svgURL(for: 415))
        host.rootView = AnyView(NativeMushafPage(svgURL: url, wordStates: try mistakeStates(), accessibilityLabel: "Quran page 415", mistakeSpeech: nil).frame(width: 520, height: 760))
        host.layoutSubtreeIfNeeded()
        for _ in 0..<100 where !c.access.words.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(c.access.words.isEmpty)
        XCTAssertFalse(c.access.words.contains { $0.isAccessibilityElement() })
    }

    /// `spots()` does no geometry work for a page with no mistake words (it runs on every refresh while recording).
    func testSpotsGuard() async throws {
        let id = try firstWordID()
        let (_, window, c) = try await hosted(states: [:])
        defer { window.orderOut(nil) }
        for state in [1, 4, 6] { c.model.states = states(id, state); XCTAssertTrue(c.spots().isEmpty, "state \(state)") }
        c.model.states = nil
        XCTAssertTrue(c.spots().isEmpty)
        c.model.states = states(id, 2)
        XCTAssertEqual(c.spots().map(\.id), [id])
    }
}

/// A picture sequence of the eye reveal across a spread (pages 415 right, 416 left): the right page from the current line, then the left.
@MainActor
final class SpreadRevealSequenceTests: XCTestCase {
    static let out = URL(fileURLWithPath: ProcessInfo.processInfo.environment["QURAN_PARITY_OUT"] ?? "/tmp/q120-parity")

    func testRevealSequence() throws {
        let mid = try PageStates.midRecitation(page: 415)
        let db = Q.database
        var hidden: [String: Int] = [:], ahead: [String: Int] = [:]
        for flat in try XCTUnwrap(db.flatIndicesByPage[416]) { for id in db.slot(atFlatIndex: flat).svgElementIds { hidden[id] = 1; ahead[id] = 6 } }
        let r = try XCTUnwrap(PageScenes.scene(page: 415)), l = try XCTUnwrap(PageScenes.scene(page: 416))
        let lead = WordReveal.leadIn(precedingAheadCounts: [mid.on.values.filter { $0 == 6 }.count])
        let rp = WordReveal.plan(old: mid.off, new: mid.on, now: 0, previous: WordReveal(), reduceMotion: false, has: { r.groups[$0] != nil }, order: { r.readingOrder(of: $0) })
        let lp = WordReveal.plan(old: hidden, new: ahead, now: 0, previous: WordReveal(), reduceMotion: false, leadIn: lead, has: { l.groups[$0] != nil }, order: { l.readingOrder(of: $0) })
        // the left page starts after the right page's own words have finished
        let rightEnd = rp.items.values.map { $0.end }.max() ?? 0, leftStart = lp.items.values.map { $0.start + $0.delay }.min() ?? 0
        XCTAssertGreaterThan(lead, 0)
        XCTAssertGreaterThanOrEqual(leftStart + 0.001, lead)
        XCTAssertGreaterThan(rightEnd, 0)
        XCTAssertFalse(lp.items.isEmpty); XCTAssertFalse(rp.items.isEmpty)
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
        XCTAssertNotEqual(frames.first?.dataProvider?.data as Data?, frames.last?.dataProvider?.data as Data?, "the reveal changes the picture")
        guard ProcessInfo.processInfo.environment["QURAN_PARITY_OUT"] != nil else { return }  // the picture is for review, written only on request
        let cols = 3, rows = 3, w = Int(size.width) * 2, h = Int(size.height)
        let ctx = CGContext(data: nil, width: w * cols, height: h * rows, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        for (i, f) in frames.enumerated() { ctx.draw(f, in: CGRect(x: (i % cols) * w, y: (rows - 1 - i / cols) * h, width: w, height: h)) }
        let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
        try FileManager.default.createDirectory(at: SpreadRevealSequenceTests.out, withIntermediateDirectories: true)
        try rep.representation(using: .png, properties: [:])!.write(to: SpreadRevealSequenceTests.out.appendingPathComponent("spread-reveal-sequence.png"))
    }
}
#endif
