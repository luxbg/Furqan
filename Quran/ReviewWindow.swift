#if DEBUG
import SwiftUI

/// Debug-only: with env QURAN_REVIEW_SCREEN=builtin|other the window is placed on a non-main screen, so a reviewer's
/// launch never lands on the owner's main display. See scripts/review/README.md.
private enum ReviewScreen {
    static var target: NSScreen? {
        guard let mode = ProcessInfo.processInfo.environment["QURAN_REVIEW_SCREEN"] else { return nil }
        if mode == "builtin", let s = NSScreen.screens.first(where: { $0.localizedName.contains("Built-in") }) { return s }
        return NSScreen.screens.first { $0 != NSScreen.main }
    }

    /// SwiftUI re-centres the window on the main display after the view appears, so the window stays invisible
    /// and is pulled back on every move or resize until it sits on the target screen.
    static func place(_ window: NSWindow) {
        guard let screen = target else { return }
        window.setFrameAutosaveName("")  // else SwiftUI restores the saved frame on the main display
        window.isRestorable = false
        for n in [NSWindow.didMoveNotification, NSWindow.didResizeNotification] {
            NotificationCenter.default.addObserver(forName: n, object: window, queue: .main) { _ in fit(window, screen) }
        }
        fit(window, screen)
    }

    private static func fit(_ window: NSWindow, _ screen: NSScreen) {
        if screen.frame.contains(window.frame) { window.alphaValue = 1; return }
        window.alphaValue = 0
        let v = screen.visibleFrame
        let size = NSSize(width: min(1512, v.width - 24), height: min(912, v.height - 24))
        window.setFrame(NSRect(x: v.midX - size.width / 2, y: v.midY - size.height / 2, width: size.width, height: size.height), display: false)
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
#endif
