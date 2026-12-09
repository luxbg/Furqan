#if os(macOS)
import AppKit
#else
import UIKit
#endif
import SwiftUI
import XCTest
@testable import Quran

/// The strip as it appears live (#205), in a window that is never ordered in: the current page is under the middle on the
/// very first frame. Reads the real scroll view; frames are written when QURAN_SHOT_DIR is set.
@MainActor
final class PageStripMotionTests: XCTestCase {
    #if os(macOS)
    nonisolated static let width: CGFloat = 700
    #else
    nonisolated static let width: CGFloat = 393
    #endif

    @Observable final class Model { var up = false; var page = 505 }

    private struct Harness: View {
        let model: Model
        var body: some View {
            ZStack(alignment: .bottom) {
                Color.black
                PageStripDock(page: model.page, shown: [model.page], returnPage: nil, go: { _ in }, goBack: {},
                              visible: model.up, digits: .western)
            }
            .frame(width: PageStripMotionTests.width, height: 200)
        }
    }

    func testCurrentPageOnFirstFrame() async throws { try await appearances(.english) }
    func testCurrentPageOnFirstFrameArabic() async throws { try await appearances(.arabic) }

    private func appearances(_ language: AppLanguage) async throws {
        let model = Model()
        let root = Harness(model: model).environment(\.locale, language.locale).environment(\.layoutDirection, language.layoutDirection)
        #if os(macOS)
        let host = NSHostingView(rootView: root)
        host.frame = NSRect(x: 0, y: 0, width: Self.width, height: 200)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)  // never ordered in
        window.contentView = host
        #else
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: Self.width, height: 200)
        let controller = UIHostingController(rootView: root)
        controller.safeAreaRegions = []
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        let host: UIView = controller.view
        #endif
        try await settle(host)

        try await show(model, host, "launch")

        // Pages turned while it is away, near and far.
        for page in [506, 42, 1, 604, 300] {
            try await hide(model, host)
            model.page = page
            try await settle(host)
            try await show(model, host, "page \(page)")
        }

        // Swipes and glides need a lit screen: with the display asleep or locked nothing animates.
        #if os(macOS)
        guard CGDisplayIsAsleep(CGMainDisplayID()) == 0,
              (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool != true else {
            throw XCTSkip("first frames checked; display asleep or locked, so no swipe or glide")
        }
        // Scrolled away, dismissed, brought back.
        let scroll = try XCTUnwrap(Self.scrollView(in: host))
        // A wheel event handed straight to the view, as a trackpad swipe over it; the pointer is not involved.
        for _ in 0..<10 {
            let wheel = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: 0, wheel2: 200, wheel3: 0))
            scroll.scrollWheel(with: try XCTUnwrap(NSEvent(cgEvent: wheel)))
            try await Task.sleep(for: .milliseconds(16))
        }
        try await settle(host)
        XCTAssertNotEqual(centred(host), model.page, "the scroll did not take")
        try await hide(model, host)
        try await show(model, host, "after scrolling away")
        #endif

        // A page turn with it up ends on the new page.
        model.page = 302
        try await settle(host)
        XCTAssertEqual(centred(host), 302)
    }

    private func settle(_ host: PlatformView) async throws {
        for _ in 0..<30 { layout(host); try await Task.sleep(for: .milliseconds(16)) }
    }

    private func show(_ model: Model, _ host: PlatformView, _ what: String) async throws {
        withAnimation(.easeOut(duration: 0.2)) { model.up = true }  // as a tap on the page does it
        for frame in 0..<12 {
            layout(host)
            XCTAssertEqual(centred(host), model.page, "\(what), frame \(frame)")
            if what == "launch", [0, 3, 11].contains(frame) { try write(host, "strip-appear-\(frame)") }
            try await Task.sleep(for: .milliseconds(16))
        }
    }

    private func hide(_ model: Model, _ host: PlatformView) async throws {
        withAnimation(.easeOut(duration: 0.2)) { model.up = false }
        try await settle(host)
    }

    #if os(macOS)
    private func layout(_ host: NSView) { host.layoutSubtreeIfNeeded() }
    #else
    private func layout(_ host: UIView) { host.layoutIfNeeded() }
    #endif

    /// The page under the middle of the strip: 604 is leftmost and in the middle at offset 0, each next one 40 on.
    private func centred(_ host: PlatformView) -> Int? {
        guard let scroll = Self.scrollView(in: host) else { return nil }
        #if os(macOS)
        let leading = scroll.documentVisibleRect.minX
        #else
        let leading = scroll.bounds.minX
        #endif
        return PageIndex.pageCount - Int((leading / 40).rounded())
    }

    private func write(_ host: PlatformView, _ name: String) throws {
        #if os(macOS)
        guard let dir = ProcessInfo.processInfo.environment["QURAN_SHOT_DIR"] else { return }
        let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
        #endif
    }

    private static func scrollView(in view: PlatformView) -> PlatformScrollView? {
        if let scroll = view as? PlatformScrollView { return scroll }
        for sub in view.subviews { if let found = scrollView(in: sub) { return found } }
        return nil
    }
}

#if os(macOS)
private typealias PlatformView = NSView
private typealias PlatformScrollView = NSScrollView
#else
private typealias PlatformView = UIView
private typealias PlatformScrollView = UIScrollView
#endif
