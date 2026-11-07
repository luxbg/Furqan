import AppKit
import SwiftUI
import Testing
import WebKit
import XCTest
@testable import Quran

@MainActor
struct MistakePopoverTests {
    private let db = Q.database

    private func snapshot(flat: Int, heard: String?) -> TrackerSnapshot {
        var s = TrackerSnapshot()
        s.phase = .tracking
        s.bound = 0
        s.statuses = [flat: .mistakeCommitted]
        s.committed.mistakeWords = [flat]
        if let heard { s.committed.attempts = [Attempt(flat: flat, heard: heard, start: 0, end: 1)] }
        return s
    }

    /// Wrong word: other letters. Vowel marks: same letters, other marks. Skipped: nothing heard.
    @Test func reasons() throws {
        let flat = Q.flat(1, 2, 1)  // الْحَمْدُ
        let expected = db.flatWords[flat].rawWord
        let wrong = try #require(MistakeInfo(flat: flat, snapshot: snapshot(flat: flat, heard: "كتاب"), database: db))
        #expect(wrong.reason == .wrongWord && wrong.heard == "كتاب" && wrong.expected == expected)
        let marks = try #require(MistakeInfo(flat: flat, snapshot: snapshot(flat: flat, heard: "الحِمد"), database: db))
        #expect(marks.reason == .vowelMarks)
        let skipped = try #require(MistakeInfo(flat: flat, snapshot: snapshot(flat: flat, heard: nil), database: db))
        #expect(skipped.reason == .skipped && skipped.heard.isEmpty)
        #expect(MistakeInfo(flat: flat, snapshot: TrackerSnapshot(), database: db) == nil, "not a mistake: no popover")
    }

    /// Nothing heard means the word was passed over: Skipped, "Not recited". (The tracker never turns a letterless word red.)
    @Test func emptyHeardIsSkipped() throws {
        let flat = Q.flat(1, 2, 1)
        let info = try #require(MistakeInfo(flat: flat, snapshot: snapshot(flat: flat, heard: ""), database: db))
        #expect(info.reason == .skipped && info.heard.isEmpty)
        #expect(MistakeCard(info: info).heardText != nil)
    }

    /// Words recited after the wrong one log attempts on it too: the first is what was heard for the word.
    @Test func firstAttemptWinsAndOnlyThisWord() throws {
        let flat = Q.flat(1, 2, 1)
        var s = snapshot(flat: flat, heard: "كتاب")
        s.committed.attempts.append(Attempt(flat: flat, heard: "بيت", start: 9, end: 10))  // wrong A, then wrong B
        s.liveAttempts = [Attempt(flat: flat + 1, heard: "نور", start: 1, end: 2)]
        #expect(try #require(MistakeInfo(flat: flat, snapshot: s, database: db)).heard == "كتاب")
        s.statuses = [flat: .correctAfterMistake]  // retried correctly: still the wrong one
        #expect(try #require(MistakeInfo(flat: flat, snapshot: s, database: db)).heard == "كتاب")
        s.liveAttempts = [Attempt(flat: flat, heard: "الحِمد", start: 0, end: 1), Attempt(flat: flat, heard: "بيت", start: 9, end: 10)]
        #expect(try #require(MistakeInfo(flat: flat, snapshot: s, database: db)).heard == "الحِمد", "live first")
    }

    /// The first attempt on a word is the next word: this one was skipped.
    @Test func hearingTheNextWordMeansSkipped() throws {
        let flat = Q.flat(1, 2, 1)
        let next = db.flatWords[flat + 1].rawWord
        let info = try #require(MistakeInfo(flat: flat, snapshot: snapshot(flat: flat, heard: next), database: db))
        #expect(info.reason == .skipped && info.heard.isEmpty)
    }

    /// A repeated word (دَكًّا دَكًّا, 89:21) heard with wrong marks is a vowel mistake, not a skip.
    @Test func repeatedWordWithWrongMarksIsVowelMarks() throws {
        let flat = Q.flat(89, 21, 5)
        #expect(db.flatWords[flat].rawWord == db.flatWords[flat + 1].rawWord)
        let info = try #require(MistakeInfo(flat: flat, snapshot: snapshot(flat: flat, heard: "دَكَّا"), database: db))
        #expect(info.reason == .vowelMarks && info.heard == "دَكَّا")
    }

    /// A bad mis-hearing of the word itself (similar letters, not the next word) is still shown as heard.
    @Test func nearMissIsStillWrongWord() throws {
        let flat = Q.flat(1, 2, 1)  // الْحَمْدُ, next word لِلَّهِ
        let info = try #require(MistakeInfo(flat: flat, snapshot: snapshot(flat: flat, heard: "الحَمْرُ"), database: db))
        #expect(info.reason == .wrongWord && info.heard == "الحَمْرُ")
    }

    /// VoiceOver reads plain strings: they follow the app language.
    @Test func titlesFollowTheAppLanguage() {
        #expect(MistakeInfo.Reason.wrongWord.title(in: .arabic) == "كلمة خاطئة")
        #expect(MistakeInfo.Reason.skipped.title(in: .arabic) == "كلمة متروكة")
        #expect(MistakeInfo.Reason.vowelMarks.title(in: .arabic) == "التشكيل")
        #expect(MistakeInfo.Reason.vowelMarks.title(in: .english) == "Vowel marks")
    }

    /// A dismissal the app did not ask for (click outside, Esc) leaves no state or observer behind.
    @Test func selfDismissalCleansUp() throws {
        let flat = Q.flat(1, 2, 1)
        let info = try #require(MistakeInfo(flat: flat, snapshot: snapshot(flat: flat, heard: "كتاب"), database: db))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 300, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
        let anchor = NSView(frame: window.contentView!.bounds)
        window.contentView!.addSubview(anchor)
        let popover = MistakePopover.show(info, relativeTo: CGRect(x: 10, y: 10, width: 40, height: 20), of: anchor)
        #expect(MistakePopover.observesWindow)
        // What AppKit sends when Esc or a click outside closes it (an offscreen test window never shows, so it sends nothing itself).
        popover.delegate?.popoverDidClose?(Notification(name: NSPopover.didCloseNotification, object: popover))
        #expect(!MistakePopover.isShown && !MistakePopover.observesWindow)
    }

    /// The popover goes with its window, however the window closes.
    @Test func closesWithItsWindow() throws {
        let flat = Q.flat(1, 2, 1)
        let info = try #require(MistakeInfo(flat: flat, snapshot: snapshot(flat: flat, heard: "كتاب"), database: db))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 300, height: 300), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let anchor = NSView(frame: window.contentView!.bounds)
        window.contentView!.addSubview(anchor)
        MistakePopover.show(info, relativeTo: CGRect(x: 10, y: 10, width: 40, height: 20), of: anchor)
        #expect(MistakePopover.isShown)
        window.close()
        #expect(!MistakePopover.isShown)
    }

    /// Any word drawn red or underlined opens a popover, whatever the eye: committed, live (no committed attempt yet),
    /// or recited-after-mistake. Words that are fine, hidden or gold do not.
    @Test func redRuleCoversCommittedLiveAndRecited() throws {
        let flat = Q.flat(1, 2, 1)
        func make(_ status: WordStatus, live: Bool = false, committed: Bool = false) -> MistakeInfo? {
            var s = TrackerSnapshot()
            s.phase = .tracking
            s.bound = 0
            s.statuses = [flat: status]
            if live { s.liveAttempts = [Attempt(flat: flat, heard: "كتاب", start: 0, end: 1)] }
            if committed { s.committed.mistakeWords = [flat]; s.committed.attempts = [Attempt(flat: flat, heard: "كتاب", start: 0, end: 1)] }
            return MistakeInfo(flat: flat, snapshot: s, database: db)
        }
        #expect(make(.mistakeLive, live: true)?.heard == "كتاب")
        #expect(make(.mistakeCommitted, committed: true)?.heard == "كتاب")
        #expect(make(.correctAfterMistake, committed: true)?.reason == .wrongWord)
        #expect(make(.correct) == nil && make(.hidden) == nil && make(.pending) == nil && make(.shown) == nil)
    }

    /// One popover at a time, closed by `close()`, nothing held afterwards, and no retain cycle.
    @Test func lifecycle() throws {
        let flat = Q.flat(1, 2, 1)
        let info = try #require(MistakeInfo(flat: flat, snapshot: snapshot(flat: flat, heard: "كتاب"), database: db))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 300, height: 300), styleMask: [.borderless], backing: .buffered, defer: false)
        let anchor = NSView(frame: window.contentView!.bounds)
        window.contentView!.addSubview(anchor)
        weak var first: NSPopover?
        autoreleasepool {
            first = MistakePopover.show(info, relativeTo: CGRect(x: 10, y: 10, width: 40, height: 20), of: anchor)
            #expect(MistakePopover.isShown)
            _ = MistakePopover.show(info, relativeTo: CGRect(x: 10, y: 10, width: 40, height: 20), of: anchor)
            #expect(first?.isShown != true, "showing a new one closes the old one")
            MistakePopover.close()
        }
        #expect(!MistakePopover.isShown)
        #expect(first == nil, "popover leaked")
    }

    /// A glyph id on its page finds the red word; the same id on a page where no such word is red finds nothing.
    @Test func lookupBySVGID() throws {
        let flat = Q.flat(1, 2, 1)
        let slot = db.slot(atFlatIndex: flat)
        let id = try #require(slot.svgElementIds.first)
        let s = snapshot(flat: flat, heard: "كتاب")
        #expect(MistakeInfo(svgID: id, page: slot.page, snapshot: s, database: db)?.flat == flat)
        #expect(MistakeInfo(svgID: id, page: slot.page + 1, snapshot: s, database: db) == nil)
    }

    private func render(_ info: MistakeInfo, _ l: AppLanguage) throws -> NSBitmapImageRep {
        let view = MistakeCard(info: info).environment(\.locale, l.locale).environment(\.layoutDirection, l.layoutDirection)
            .background(Theme.surface)
        let r = ImageRenderer(content: view)
        r.scale = 2
        return NSBitmapImageRep(cgImage: try #require(r.cgImage))
    }

    /// Titles, "You said" and the empty-heard texts exist in both languages, and the card draws in each.
    @Test func localisedAndDrawn() throws {
        let flat = Q.flat(1, 2, 1)
        for l in AppLanguage.allCases {
            for key: String.LocalizationValue in ["Wrong word", "Skipped", "Vowel marks", "You said", "Not recited"] {
                let en = String(localized: key, bundle: AppLanguage.english.bundle, locale: AppLanguage.english.locale)
                let t = String(localized: key, bundle: l.bundle, locale: l.locale)
                #expect(l == .english || t != en, "\(key) untranslated in \(l)")
            }
            for heard in ["كتاب", ""] {
                let img = try render(try #require(MistakeInfo(flat: flat, snapshot: snapshot(flat: flat, heard: heard.isEmpty ? nil : heard), database: db)), l)
                #expect(img.pixelsWide > 400 && img.pixelsHigh > 100)
            }
        }
    }
}

/// Loads a real mushaf page with one red word and checks the word's hit box is where it is drawn, at several sizes.
@MainActor
final class MistakeTapHitTests: XCTestCase {
    func testRedWordHitBoxMatchesDrawnWord() async throws {
        let flats = try XCTUnwrap(Q.database.flatIndicesByPage[3])
        let redID = try XCTUnwrap(Q.database.slot(atFlatIndex: flats[5]).svgElementIds.first)
        for size in [CGSize(width: 700, height: 1000), CGSize(width: 420, height: 640)] {
            let web = try await PageWeb.load(page: 3, states: [redID: WordRenderState.red.rawValue], size: size)
            let image = try await web.takeSnapshot(configuration: WKSnapshotConfiguration())
            let rep = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(image.tiffRepresentation)))
            let scale = Double(rep.pixelsWide) / Double(web.bounds.width)
            var minX = Int.max, maxX = 0, minY = Int.max, maxY = 0, n = 0
            for y in stride(from: 0, to: rep.pixelsHigh, by: 2) {
                for x in stride(from: 0, to: rep.pixelsWide, by: 2) {
                    guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB),
                          c.redComponent > 0.7, c.greenComponent < 0.5, c.blueComponent < 0.5, c.alphaComponent > 0.5 else { continue }
                    n += 1; minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
                }
            }
            XCTAssertGreaterThan(n, 5, "no red word drawn at \(size)")
            let cx = Double(minX + maxX) / 2 / scale, cy = Double(minY + maxY) / 2 / scale
            let hit = try await web.evaluateJavaScript("__hitMistake(\(cx), \(cy))") as? [String: Any]
            XCTAssertEqual(hit?["id"] as? String, redID, "no hit on the red word's centre at \(size)")
            let x = try XCTUnwrap(hit?["x"] as? Double), y = try XCTUnwrap(hit?["y"] as? Double)
            let w = try XCTUnwrap(hit?["w"] as? Double), h = try XCTUnwrap(hit?["h"] as? Double)
            XCTAssertLessThanOrEqual(x, Double(minX) / scale + 2)
            XCTAssertLessThanOrEqual(y, Double(minY) / scale + 2)
            XCTAssertGreaterThanOrEqual(x + w, Double(maxX) / scale - 2)
            XCTAssertGreaterThanOrEqual(y + h, Double(maxY) / scale - 2)
            XCTAssertLessThan(w, Double(maxX - minX) / scale * 1.6 + 10)
            let miss = try await web.evaluateJavaScript("__hitMistake(5, 5)")
            XCTAssertTrue(miss is NSNull || miss == nil)
        }
    }

    /// Red and underlined words answer (a mistake with the eye on or off); gold, masked, hinted and plain words do not.
    func testOnlyRedWordsAreHit() async throws {
        let flats = try XCTUnwrap(Q.database.flatIndicesByPage[3])
        let id = try XCTUnwrap(Q.database.slot(atFlatIndex: flats[5]).svgElementIds.first)
        let web = try await PageWeb.load(page: 3, states: [id: WordRenderState.red.rawValue])
        func hitsAnywhere() async throws -> Bool {
            try await web.evaluateJavaScript("(function() { for (var y = 0; y < innerHeight; y += 4) for (var x = 0; x < innerWidth; x += 4) if (__hitMistake(x, y)) return true; return false; })()") as? Bool ?? false
        }
        let red = try await hitsAnywhere()
        XCTAssertTrue(red)
        _ = try await web.evaluateJavaScript("setWordStates({'\(id)': \(WordRenderState.underlined.rawValue)})")
        let underlined = try await hitsAnywhere()
        XCTAssertTrue(underlined, "an underlined mistake (eye off) is tappable")
        for state in [WordRenderState.current, .masked, .hinted, .ahead] {
            _ = try await web.evaluateJavaScript("setWordStates({'\(id)': \(state.rawValue)})")
            let hit = try await hitsAnywhere()
            XCTAssertFalse(hit, "\(state) must not be tappable")
        }
    }

    private func container(page: Int, states: [String: Int], speech: ((String) -> (title: String, word: String)?)?, onTap: @escaping (String, CGRect, NSView) -> Bool = { _, _, _ in true }) async throws -> (PageContainer, NSHostingView<AnyView>) {
        let url = try XCTUnwrap(QuranPageStore().svgURL(for: page))
        let size = CGSize(width: 520, height: 760)
        let host = NSHostingView(rootView: AnyView(MushafPageView(svgURL: url, wordStates: states, onMistakeTap: onTap, mistakeSpeech: speech).frame(width: size.width, height: size.height)))
        host.frame = NSRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()
        func find(_ v: NSView) -> PageContainer? { (v as? PageContainer) ?? v.subviews.lazy.compactMap(find).first }
        let c = try XCTUnwrap(find(host))
        for _ in 0..<500 {
            let ready = try? await c.web.evaluateJavaScript("document.readyState === 'complete' && typeof setWordStates === 'function' && document.getElementById('crop-content').style.visibility === 'visible'") as? Bool
            if ready == true { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        // The elements arrive after a JS round trip.
        for _ in 0..<100 where c.access.words.isEmpty && speech != nil { try await Task.sleep(for: .milliseconds(20)) }
        return (c, host)
    }

    /// Each mistake word gets a real control over its drawn rect: VoiceOver button, keyboard stop with a focus ring,
    /// Space/Return and press open the popover. The layer never takes a click, and focus survives a refresh.
    func testMistakeWordsAreControlsOverTheWords() async throws {
        let flats = try XCTUnwrap(Q.database.flatIndicesByPage[3])
        let id = try XCTUnwrap(Q.database.slot(atFlatIndex: flats[5]).svgElementIds.first)
        var taps: [String] = []
        let (c, host) = try await container(page: 3, states: [id: WordRenderState.underlined.rawValue],
                                            speech: { $0 == id ? ("Wrong word", "الْحَمْدُ") : nil },
                                            onTap: { id, _, _ in taps.append(id); return true })
        defer { _ = host }
        XCTAssertEqual(c.access.words.count, 1)
        let key = try XCTUnwrap(c.access.words.first)
        XCTAssertTrue(key.accessibilityRole() == NSAccessibility.Role.button)
        XCTAssertEqual(key.accessibilityLabel(), "Wrong word")
        XCTAssertEqual(key.accessibilityValue() as? String, "الْحَمْدُ")
        // The frame is the rect the page reports for the word.
        let rects = try await c.web.evaluateJavaScript("__redRects()") as? [[String: Any]]
        let r = try XCTUnwrap(rects?.first)
        XCTAssertEqual(r["id"] as? String, id)
        for (k, v) in [("x", key.frame.minX), ("y", key.frame.minY), ("w", key.frame.width), ("h", key.frame.height)] {
            XCTAssertEqual(v, (r[k] as? Double) ?? -1, accuracy: 0.5, k)
        }
        XCTAssertGreaterThan(key.frame.width, 4)
        // Keyboard: a stop with a focus ring; Space and Return press, other keys do not.
        XCTAssertTrue(key.acceptsFirstResponder && key.canBecomeKeyView)
        XCTAssertFalse(key.focusRingMaskBounds.isEmpty)
        XCTAssertNotEqual(key.focusRingType, .none)
        let window = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        XCTAssertTrue(window.makeFirstResponder(key))
        func press(_ ch: String, _ code: UInt16) {
            key.keyDown(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: ch, charactersIgnoringModifiers: ch, isARepeat: false, keyCode: code)!)
        }
        press(" ", 49); press("\r", 36); press("a", 0)
        XCTAssertEqual(taps, [id, id])
        XCTAssertTrue(key.accessibilityPerformPress())
        XCTAssertEqual(taps.count, 3)
        // Click-through, and a refresh keeps the same view (so VoiceOver and keyboard focus stay).
        XCTAssertNil(c.access.hitTest(NSPoint(x: key.frame.midX, y: key.frame.midY)))
        XCTAssertFalse(c.access.isAccessibilityElement())
        c.coordinator?.refreshAccessibility()
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertTrue(c.access.words.first === key, "view reused")
        XCTAssertTrue(window.firstResponder === key, "focus kept")
    }

    /// A new page, through the real update path, clears the old page's controls and ignores a lookup in flight.
    func testPageChangeClearsControls() async throws {
        let flats = try XCTUnwrap(Q.database.flatIndicesByPage[3])
        let id = try XCTUnwrap(Q.database.slot(atFlatIndex: flats[5]).svgElementIds.first)
        let (c, host) = try await container(page: 3, states: [id: WordRenderState.red.rawValue], speech: { _ in ("t", "w") })
        XCTAssertEqual(c.access.words.count, 1)
        c.coordinator?.refreshAccessibility()  // a lookup in flight...
        let next = try XCTUnwrap(QuranPageStore().svgURL(for: 4))
        let size = host.frame.size
        host.rootView = AnyView(MushafPageView(svgURL: next, wordStates: [:], mistakeSpeech: { _ in ("t", "w") }).frame(width: size.width, height: size.height))
        host.layoutSubtreeIfNeeded()  // ...the page changes through updateNSView
        XCTAssertTrue(c.access.words.isEmpty, "cleared at once")
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertTrue(c.access.words.isEmpty, "stale result ignored")
    }

    /// Existing controls announce the current speech (language change), not the one they were made with.
    func testSpeechFollowsTheCurrentClosure() async throws {
        let flats = try XCTUnwrap(Q.database.flatIndicesByPage[3])
        let id = try XCTUnwrap(Q.database.slot(atFlatIndex: flats[5]).svgElementIds.first)
        let (c, host) = try await container(page: 3, states: [id: WordRenderState.red.rawValue], speech: { _ in ("Wrong word", "A") })
        defer { _ = host }
        let key = try XCTUnwrap(c.access.words.first)
        XCTAssertEqual(key.accessibilityLabel(), "Wrong word")
        c.coordinator?.setMistakeSpeech { _ in ("كلمة خاطئة", "B") }
        XCTAssertEqual(key.accessibilityLabel(), "كلمة خاطئة")
        XCTAssertEqual(key.accessibilityValue() as? String, "B")
    }

    // MARK: Keys on their own layer

    private func layer(_ words: [(String, CGRect)], taps: @escaping (String, CGRect) -> Void = { _, _ in }) -> (MistakeAccessLayer, NSWindow, NSView) {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 600, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        let web = NSView(frame: window.contentView!.bounds)
        let layer = MistakeAccessLayer(frame: window.contentView!.bounds)
        layer.fallbackFocus = web
        window.contentView!.addSubview(web)
        window.contentView!.addSubview(layer)
        show(layer, words, taps)
        return (layer, window, web)
    }

    private func show(_ layer: MistakeAccessLayer, _ words: [(String, CGRect)], _ taps: @escaping (String, CGRect) -> Void = { _, _ in }) {
        layer.show(words.map { (id: $0.0, rect: $0.1) }) { id, _ in MistakeKey(id: id, speech: { nil }, press: { taps(id, $0); return true }) }
    }

    private func key(_ ch: String, _ code: UInt16, repeat rep: Bool = false, _ flags: NSEvent.ModifierFlags = []) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil, characters: ch, charactersIgnoringModifiers: ch, isARepeat: rep, keyCode: code)!
    }

    /// Space, Return and VoiceOver press anchor at the word's frame now, after a reflow moved it.
    func testPressUsesTheCurrentFrame() {
        var last: CGRect?
        let (l, _, _) = layer([("a", CGRect(x: 10, y: 10, width: 40, height: 20))]) { _, r in last = r }
        let moved = CGRect(x: 100, y: 200, width: 50, height: 25)
        show(l, [("a", moved)]) { _, r in last = r }
        let k = l.words[0]
        k.keyDown(with: key(" ", 49)); XCTAssertEqual(last, moved)
        last = nil; k.keyDown(with: key("\r", 36)); XCTAssertEqual(last, moved)
        last = nil; _ = k.accessibilityPerformPress(); XCTAssertEqual(last, moved)
    }

    /// A held key and a modified key do not open it.
    func testRepeatsAndModifiersAreIgnored() {
        var n = 0
        let (l, _, _) = layer([("a", CGRect(x: 10, y: 10, width: 40, height: 20))]) { _, _ in n += 1 }
        let k = l.words[0]
        k.keyDown(with: key("\r", 36, repeat: true)); XCTAssertEqual(n, 0)
        k.keyDown(with: key("\r", 36, .command)); XCTAssertEqual(n, 0)
        k.keyDown(with: key(" ", 49, .shift)); XCTAssertEqual(n, 0)
        k.keyDown(with: key("\r", 36)); XCTAssertEqual(n, 1)
    }

    /// Tab order is reading order: rows top to bottom, right to left within a row, whatever order words arrive in.
    func testKeysAreInReadingOrder() {
        func r(_ x: CGFloat, _ y: CGFloat) -> CGRect { CGRect(x: x, y: y, width: 40, height: 20) }
        let arrival: [(String, CGRect)] = [("c", r(100, 52)), ("a2", r(300, 11)), ("d", r(300, 90)), ("a1", r(400, 10)), ("b", r(500, 50))]
        let (l, _, _) = layer(arrival)
        XCTAssertEqual(l.words.map(\.wordID), ["a1", "a2", "b", "c", "d"])
        show(l, arrival + [("e", r(50, 12))])  // a later word joins the first row
        XCTAssertEqual(l.words.map(\.wordID), ["a1", "a2", "e", "b", "c", "d"])
    }

    /// Real Tab traversal (the window's key-view loop) follows reading order, forwards and backwards.
    func testTabTraversalFollowsReadingOrder() {
        func r(_ x: CGFloat, _ y: CGFloat) -> CGRect { CGRect(x: x, y: y, width: 40, height: 20) }
        // Arrival and geometry both disagree with reading order (left to right would be a2, a1 ...).
        let (l, window, _) = layer([("c", r(100, 52)), ("a2", r(100, 11)), ("a1", r(400, 10)), ("b", r(500, 50))])
        let ids = ["a1", "a2", "b", "c"]
        XCTAssertEqual(l.words.map(\.wordID), ids)
        XCTAssertTrue(window.makeFirstResponder(l.words[0]))
        var seen = [(window.firstResponder as? MistakeKey)?.wordID]
        for _ in 1..<ids.count { window.selectNextKeyView(nil); seen.append((window.firstResponder as? MistakeKey)?.wordID) }
        XCTAssertEqual(seen, ids)
        var back = [(window.firstResponder as? MistakeKey)?.wordID]
        for _ in 1..<ids.count { window.selectPreviousKeyView(nil); back.append((window.firstResponder as? MistakeKey)?.wordID) }
        XCTAssertEqual(back, ids.reversed())
    }

    private final class Stop: NSView {
        override var acceptsFirstResponder: Bool { true }
        override var canBecomeKeyView: Bool { true }
    }

    /// Tab leaves the red words forwards into the next view and Shift-Tab backwards into the previous one, and Tab from the
    /// page enters them: no focus trap.
    func testTabEntersAndLeavesTheChain() {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 600, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        let bounds = window.contentView!.bounds
        let before = Stop(frame: CGRect(x: 0, y: 0, width: 50, height: 20)), page = Stop(frame: bounds)
        let l = MistakeAccessLayer(frame: bounds), after = Stop(frame: CGRect(x: 0, y: 580, width: 50, height: 20))
        l.fallbackFocus = page
        for v in [before, page, l, after] { window.contentView!.addSubview(v) }
        show(l, [("a", CGRect(x: 400, y: 10, width: 40, height: 20)), ("b", CGRect(x: 100, y: 10, width: 40, height: 20))])
        let (a, b) = (l.words[0], l.words[1])
        func tab(from v: NSView, _ forward: Bool = true) -> NSResponder? {
            XCTAssertTrue(window.makeFirstResponder(v))
            forward ? window.selectNextKeyView(nil) : window.selectPreviousKeyView(nil)
            return window.firstResponder
        }
        XCTAssertTrue(tab(from: page) === a, "Tab from the page enters the red words")
        XCTAssertTrue(tab(from: b) === after, "Tab from the last red word reaches the next view")
        XCTAssertTrue(tab(from: a, false) === page, "Shift-Tab from the first red word reaches the previous view")
        XCTAssertTrue(tab(from: after, false) === b, "Shift-Tab from the next view comes back to the last red word")
        XCTAssertTrue(tab(from: a) === b)
    }

    /// Facing spread: two pages with red words chain one after the other, then on to whatever follows.
    func testTabAcrossAFacingSpread() {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 600, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        let bounds = window.contentView!.bounds
        let pageR = Stop(frame: bounds), pageL = Stop(frame: bounds), after = Stop(frame: CGRect(x: 0, y: 580, width: 50, height: 20))
        let layerR = MistakeAccessLayer(frame: bounds), layerL = MistakeAccessLayer(frame: bounds)
        layerR.fallbackFocus = pageR; layerL.fallbackFocus = pageL
        for v in [pageR, layerR, pageL, layerL, after] { window.contentView!.addSubview(v) }
        show(layerR, [("r1", CGRect(x: 400, y: 10, width: 40, height: 20)), ("r2", CGRect(x: 100, y: 10, width: 40, height: 20))])
        show(layerL, [("l1", CGRect(x: 400, y: 10, width: 40, height: 20))])
        XCTAssertTrue(window.makeFirstResponder(pageR))
        var seen: [String] = []
        for _ in 0..<6 {
            window.selectNextKeyView(nil)
            let r = window.firstResponder
            seen.append((r as? MistakeKey)?.wordID ?? (r === pageL ? "pageL" : r === after ? "after" : "?"))
        }
        XCTAssertEqual(seen, ["r1", "r2", "pageL", "l1", "after", "after"], "the chain ends at the last view; what lies beyond it is AppKit's (this bare window does not wrap)")
    }

    /// When all the words go away the page's own nextKeyView comes back: nil stays nil, an explicit one is restored.
    func testPageKeyViewIsRestoredWhenTheChainEmpties() {
        for explicit in [false, true] {
            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 600, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
            let bounds = window.contentView!.bounds
            let page = Stop(frame: bounds), other = Stop(frame: CGRect(x: 0, y: 580, width: 50, height: 20))
            let l = MistakeAccessLayer(frame: bounds)
            l.fallbackFocus = page
            for v in [page, l] + (explicit ? [other] : []) { window.contentView!.addSubview(v) }
            if explicit { page.nextKeyView = other }
            let original = page.nextKeyView
            let words: [(String, CGRect)] = [("a", CGRect(x: 10, y: 10, width: 40, height: 20))]
            show(l, words)
            XCTAssertTrue(page.nextKeyView === l.words.first)
            show(l, [])
            XCTAssertTrue(page.nextKeyView === original, "explicit: \(explicit)")
            show(l, words); show(l, [])  // and again
            XCTAssertTrue(page.nextKeyView === original)
        }
    }

    /// Something else sets the page's nextKeyView while the chain is up: that is kept, not overwritten by a stale value; a
    /// hidden original is replaced by the next focusable view on restore.
    func testExternalAndHiddenOriginals() {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 600, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        let bounds = window.contentView!.bounds
        let page = Stop(frame: bounds), old = Stop(frame: .zero), new = Stop(frame: .zero), next = Stop(frame: .zero)
        let l = MistakeAccessLayer(frame: bounds)
        l.fallbackFocus = page
        for v in [page, l, old, new, next] { window.contentView!.addSubview(v) }
        let words: [(String, CGRect)] = [("a", CGRect(x: 10, y: 10, width: 40, height: 20))]
        page.nextKeyView = old
        show(l, words)
        XCTAssertTrue(l.words[0].nextKeyView === old)
        page.nextKeyView = new                 // set from elsewhere while the chain is up
        show(l, words)
        XCTAssertTrue(page.nextKeyView === l.words[0] && l.words[0].nextKeyView === new, "recaptured, tail follows it")
        show(l, [])
        XCTAssertTrue(page.nextKeyView === new, "restores the new value, not the stale one")
        // Set elsewhere and left alone when the chain empties: it stays.
        show(l, words)
        page.nextKeyView = old
        show(l, [])
        XCTAssertTrue(page.nextKeyView === old)
        // A hidden original is not restored: the next focusable view is.
        page.nextKeyView = old
        show(l, words)
        old.isHidden = true
        show(l, [])
        XCTAssertTrue(page.nextKeyView === new, "next focusable after the layer (old is hidden)")
    }

    /// The view after the words is looked up on every link: hide the old one and the tail moves on.
    func testTailFollowsWhatFollowsNow() {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 600, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        let bounds = window.contentView!.bounds
        let page = Stop(frame: bounds), a1 = Stop(frame: .zero), a2 = Stop(frame: .zero)
        let l = MistakeAccessLayer(frame: bounds)
        l.fallbackFocus = page
        for v in [page, l, a1, a2] { window.contentView!.addSubview(v) }
        let words: [(String, CGRect)] = [("a", CGRect(x: 10, y: 10, width: 40, height: 20))]
        show(l, words)
        XCTAssertTrue(l.words[0].nextKeyView === a1)
        a1.isHidden = true
        show(l, words)
        XCTAssertTrue(l.words[0].nextKeyView === a2, "tail recomputed")
        a2.isHidden = true
        show(l, words)
        XCTAssertNil(l.words[0].nextKeyView, "nothing follows: no dangling link")
    }

    /// A key that has focus and goes away hands focus to another key, or back to the page.
    func testFocusIsHandedOver() {
        let (l, window, web) = layer([("a", CGRect(x: 400, y: 10, width: 40, height: 20)), ("b", CGRect(x: 100, y: 10, width: 40, height: 20))])
        XCTAssertTrue(window.makeFirstResponder(l.words[0]))
        show(l, [("b", CGRect(x: 100, y: 10, width: 40, height: 20))])
        XCTAssertTrue(window.firstResponder === l.words.first, "next key")
        show(l, [])
        XCTAssertTrue(window.firstResponder === web, "back to the page")
    }

    /// The heir is the nearest key in reading order: the next one, else the previous one.
    func testFocusGoesToTheNearestKey() {
        func r(_ x: CGFloat) -> CGRect { CGRect(x: x, y: 10, width: 40, height: 20) }
        let all: [(String, CGRect)] = [("a", r(500)), ("b", r(400)), ("c", r(300)), ("d", r(200))]
        let (l, window, _) = layer(all)
        XCTAssertTrue(window.makeFirstResponder(l.words[1]))  // b
        show(l, all.filter { $0.0 != "b" })
        XCTAssertEqual((window.firstResponder as? MistakeKey)?.wordID, "c", "next in reading order, not the first key")
        show(l, [all[0], all[2], all[3]])  // c has focus; a, c, d stay
        XCTAssertEqual((window.firstResponder as? MistakeKey)?.wordID, "c", "focus stays while its key stays")
        show(l, [all[0]])  // c goes with d: the only one left is a, the previous one
        XCTAssertEqual((window.firstResponder as? MistakeKey)?.wordID, "a")
    }

    /// Not tappable (no session, overlay open, page off screen): no elements at all, same as the mouse.
    func testNoElementsWhenNotTappable() async throws {
        let flats = try XCTUnwrap(Q.database.flatIndicesByPage[3])
        let id = try XCTUnwrap(Q.database.slot(atFlatIndex: flats[5]).svgElementIds.first)
        let (c, host) = try await container(page: 3, states: [id: WordRenderState.red.rawValue], speech: nil)
        defer { _ = host }
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertTrue(c.access.words.isEmpty)
    }
}
