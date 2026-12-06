#if os(macOS)
#if DEBUG
import SwiftUI

/// Debug-only: with env QURAN_REVIEW_SCREEN=builtin|other the window is placed on a non-main screen, so a reviewer's
/// launch never lands on the owner's main display. See scripts/review/README.md.
private final class ReviewScreen {
    /// `screens[0]` is the primary display (origin 0,0); `NSScreen.main` is only the key window's screen.
    static var target: NSScreen? {
        guard let mode = ProcessInfo.processInfo.environment["QURAN_REVIEW_SCREEN"] else { return nil }
        if mode == "builtin", let s = NSScreen.screens.first(where: { $0.localizedName.contains("Built-in") }) { return s }
        return NSScreen.screens.dropFirst().first
    }

    private let window: NSWindow
    private let screen: NSScreen
    private var fitting = false
    private var attempts = 0
    private static var placers: [ReviewScreen] = []

    private init(_ window: NSWindow, _ screen: NSScreen) { self.window = window; self.screen = screen }

    /// SwiftUI re-centres the window on the primary display after the view appears, so the window stays invisible
    /// and is pulled back on every move or resize until it sits on the target screen. If it never fits it stays invisible.
    static func place(_ window: NSWindow) {
        guard let screen = target, !placers.contains(where: { $0.window === window }) else { return }
        let p = ReviewScreen(window, screen)
        placers.append(p)
        window.setFrameAutosaveName("")  // else SwiftUI restores the saved frame on the main display
        window.isRestorable = false
        for n in [NSWindow.didMoveNotification, NSWindow.didResizeNotification] {
            NotificationCenter.default.addObserver(forName: n, object: window, queue: .main) { _ in p.fit() }
        }
        p.fit()
    }

    private func fit() {
        guard !fitting else { return }  // setFrame posts the notifications that call this again
        fitting = true; defer { fitting = false }
        if screen.frame.contains(window.frame) { window.alphaValue = 1; return }
        attempts += 1
        guard attempts <= 200 else { return }  // SwiftUI keeps fighting: stay invisible rather than show on the primary display
        window.alphaValue = 0
        let v = screen.visibleFrame
        let size = NSSize(width: min(1512, v.width - 24), height: min(912, v.height - 24))
        window.setFrame(NSRect(x: v.midX - size.width / 2, y: v.midY - size.height / 2, width: size.width, height: size.height), display: false)
        if screen.frame.contains(window.frame) { window.alphaValue = 1 }  // setFrame's own notifications were skipped above
    }
}

private struct ReviewPlacer: NSViewRepresentable {
    final class V: NSView {
        override func viewWillMove(toWindow w: NSWindow?) { if let w { ReviewScreen.place(w) } }
    }
    func makeNSView(context: Context) -> NSView { V() }
    func updateNSView(_ v: NSView, context: Context) {}
}

extension View {
    func reviewWindowPlacement() -> some View { background(ReviewPlacer()) }
}
extension View {
    /// QURAN_REVIEW_SIZE=900x880 pins the content to that size (review screenshots at a given window size); unset leaves the frame alone.
    func reviewContentSize() -> some View {
        let want = (ProcessInfo.processInfo.environment["QURAN_REVIEW_SIZE"] ?? "").split(separator: "x").compactMap { Double($0) }
        return Group {
            if want.count == 2 { frame(width: want[0], height: want[1]) } else { frame(minWidth: 420, idealWidth: 1512, minHeight: 760, idealHeight: 912) }
        }
    }
}
#endif
#endif
