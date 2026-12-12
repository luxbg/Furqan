#if os(macOS)
import AppKit
import SwiftUI
import XCTest
@testable import Quran

/// Real mouse events handed to a window nobody can see (#205): every page on view answers its own click, and so do the
/// buttons beside the strip and in Go to. The pointer itself is not touched.
@MainActor
final class PageStripClickTests: XCTestCase {
    private final class Log { var pages: [Int] = []; var back = 0; var closed = 0 }

    /// Says it is key, or SwiftUI swallows a click as the one that would activate it. A popover is made as invisible as it is.
    private final class HiddenWindow: NSWindow {
        var popovers = 0
        override var isKeyWindow: Bool { true }
        override var canBecomeKey: Bool { true }
        override func addChildWindow(_ child: NSWindow, ordered place: NSWindow.OrderingMode) {
            popovers += 1
            child.alphaValue = 0
            super.addChildWindow(child, ordered: place)
        }
    }

    func testStripEnglishSinglePage() async throws { try await strip(.english, step: 1) }
    func testStripArabicSpread() async throws { try await strip(.arabic, step: 2) }

    private func strip(_ language: AppLanguage, step: Int) async throws {
        let log = Log()
        let size = CGSize(width: 700, height: 200)
        let dock = ZStack(alignment: .bottom) {
            Color.black
            PageStripDock(page: 505, position: 505, step: step, returnPage: 151, go: { log.pages.append($0) }, goBack: { log.back += 1 }, digits: .western)
        }
        let (window, _) = try await open(dock, size: size, language: language)
        defer { window.orderOut(nil) }

        // Every page on view, including the ones fading at the ends. The mushaf runs right to left in both languages.
        // The strip is what lies between two buttons of one size, so its middle is the window's.
        let middle = NSPoint(x: size.width / 2, y: 30)
        for offset in [-5, -4, -3, -2, -1, 1, 2, 3, 4, 5, 0] {
            log.pages = []
            try await click(window, NSPoint(x: middle.x + (CGFloat(offset) + CGFloat(step - 1) / 2) * 40, y: middle.y))
            XCTAssertEqual(log.pages, [505 - offset], "\(language.rawValue): \(offset) thumbnails from the middle")
        }

        let ends = [NSPoint(x: 68, y: 30), NSPoint(x: size.width - 68, y: 30)]
        let (list, back) = language == .arabic ? (ends[1], ends[0]) : (ends[0], ends[1])
        try await click(window, back)
        XCTAssertEqual(log.back, 1, "back button")
        // A popover fades in on a real screen whatever its parent does, so it is only opened with nobody there to see it.
        guard CGDisplayIsAsleep(CGMainDisplayID()) != 0 || (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool == true else { return }
        try await click(window, list)
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(window.popovers, 1, "Go to button")
        window.childWindows?.forEach { $0.close() }
    }

    @Observable final class Model { var position: CGFloat = 505 }

    /// A move of the position under an animation passes through the pages between, as the page does, not after it.
    func testStripGlides() async throws {
        guard CGDisplayIsAsleep(CGMainDisplayID()) == 0,
              (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool != true else {
            throw XCTSkip("display asleep or locked: nothing animates")
        }
        let log = Log(), model = Model()
        struct Harness: View {
            let model: Model, log: Log
            var body: some View {
                ZStack(alignment: .bottom) {
                    Color.black
                    PageStripDock(page: 505, position: model.position, step: 1, returnPage: 151, go: { log.pages.append($0) }, goBack: {}, digits: .western)
                }
            }
        }
        let (window, _) = try await open(Harness(model: model, log: log), size: CGSize(width: 700, height: 200), language: .english)
        defer { window.orderOut(nil) }
        withAnimation(.spring(response: 1.2, dampingFraction: 1)) { model.position = 525 }
        var seen: [Int] = []
        for _ in 0..<8 {
            log.pages = []
            try await click(window, NSPoint(x: 350, y: 30), quickly: true)
            try await Task.sleep(for: .milliseconds(100))
            seen += log.pages
        }
        XCTAssertEqual(seen, seen.sorted(), "never backwards")
        XCTAssertTrue(seen.contains { $0 > 505 && $0 < 525 }, "passed between the two: \(seen)")
    }

    /// Opening the index leaves the page where it is (the real reading screen, a click on the list button).
    func testOpeningIndexKeepsPage() async throws {
        let key = "lastReadPage", saved = UserDefaults.standard.object(forKey: key)
        defer { if let saved { UserDefaults.standard.set(saved, forKey: key) } else { UserDefaults.standard.removeObject(forKey: key) } }
        UserDefaults.standard.set(413, forKey: key)
        let size = CGSize(width: 1200, height: 760)
        let (window, _) = try await open(ContentView(), size: size, language: .english)
        defer { window.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(1500))
        func find(_ label: String, _ e: Any?, _ depth: Int = 0) -> NSObject? {
            guard depth < 40, let e = e as? NSObject else { return nil }
            if e.value(forKey: "accessibilityLabel") as? String == label { return e }
            for c in (e.value(forKey: "accessibilityChildren") as? [Any]) ?? [] { if let f = find(label, c, depth + 1) { return f } }
            return nil
        }
        _ = try XCTUnwrap(find("Show Pages", window.contentView)).perform(Selector(("accessibilityPerformPress")))  // brings the strip
        try await Task.sleep(for: .milliseconds(800))
        let list = try XCTUnwrap(find("Go to", window.contentView))
        let frame = try XCTUnwrap(list.value(forKey: "accessibilityFrame") as? NSRect)
        try await click(window, NSPoint(x: frame.midX - window.frame.minX, y: frame.midY - window.frame.minY))
        try await Task.sleep(for: .milliseconds(1500))
        XCTAssertEqual(window.popovers, 1, "index open")
        XCTAssertEqual(UserDefaults.standard.integer(forKey: key), 413)
        window.childWindows?.forEach { $0.close() }
    }

    func testGoTo() async throws {
        for language in AppLanguage.allCases {
            let log = Log()
            let size = CGSize(width: 360, height: 480)
            let view = GoToView(page: 505, digits: .western, close: { log.closed += 1 }, go: { log.pages.append($0) })
            let (window, _) = try await open(view, size: size, language: language)
            defer { window.orderOut(nil) }
            let rtl = language == .arabic
            // Points as the screenshots are read: from the top, and mirrored where the layout is.
            func tap(_ x: CGFloat, _ y: CGFloat, mirrored: Bool = true) async throws {
                try await click(window, NSPoint(x: rtl && mirrored ? size.width - x : x, y: size.height - y))
                try await Task.sleep(for: .milliseconds(150))
            }

            try await tap(330, 30)
            XCTAssertEqual(log.closed, 1, "\(language.rawValue) close")
            // A row anywhere along its width: surah, juz and hizb tabs in turn.
            for tab in [59, 139, 221] as [CGFloat] {
                try await tap(tab, 82)
                for x in [30, 180, 330] as [CGFloat] {
                    log.pages = []
                    try await tap(x, 262)
                    XCTAssertEqual(log.pages.count, 1, "\(language.rawValue) tab at \(tab): row at \(x)")
                }
            }
            // The number pad reads left to right in both languages: 4, 2, delete, 2, Go.
            try await tap(301, 82)
            log.pages = []
            for (x, y) in [(86, 276), (180, 214), (86, 400), (180, 214), (274, 400)] as [(CGFloat, CGFloat)] {
                try await tap(x, y, mirrored: false)
            }
            XCTAssertEqual(log.pages, [42], "\(language.rawValue) keypad")
        }
    }

    /// In, but transparent, behind everything and far off every screen: events only reach a window that is in.
    private func open(_ view: some View, size: CGSize, language: AppLanguage) async throws -> (HiddenWindow, NSView) {
        let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height)
            .environment(\.locale, language.locale).environment(\.layoutDirection, language.layoutDirection))
        host.frame = NSRect(origin: .zero, size: size)
        let window = HiddenWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.alphaValue = 0
        window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        window.orderBack(nil)
        for _ in 0..<30 { host.layoutSubtreeIfNeeded(); try await Task.sleep(for: .milliseconds(16)) }
        return (window, host)
    }

    private func click(_ window: NSWindow, _ point: NSPoint, quickly: Bool = false) async throws {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            window.sendEvent(try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                                                              timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                                              context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)))
            if !quickly { try await Task.sleep(for: .milliseconds(50)) }  // a moving strip would carry the page away from under the press
        }
    }
}
#endif
