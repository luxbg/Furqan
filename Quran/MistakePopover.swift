import AppKit
import SwiftUI

/// Native popover (arrow, transient dismissal, Esc closes) shown when a red word is tapped during a session: the word as
/// written, and what the recognizer heard. Read only: it never changes the score or the tracker.
enum MistakePopover {
    private static var current: NSPopover?
    /// Clears `current` whichever way the popover closes (click outside, Esc, `close()`), so none is held stale.
    private final class Delegate: NSObject, NSPopoverDelegate {
        func popoverDidClose(_ notification: Notification) {
            if current === notification.object as? NSPopover { forget() }
        }
    }
    private static let delegate = Delegate()
    private static var windowClose: Any?
    static var isShown: Bool { current != nil }
    /// Whether the window-close observer is installed (only while a popover is up).
    static var observesWindow: Bool { windowClose != nil }

    /// KFGQPC Hafs Uthmanic script, bundled in Resources; registered for this process on first use.
    static let uthmaniFontName: String = {
        if let url = Bundle.main.url(forResource: "UthmanicHafs_V22", withExtension: "ttf") {
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        }
        return "KFGQPC HAFS Uthmanic Script"
    }()

    @discardableResult
    static func show(_ info: MistakeInfo, relativeTo rect: CGRect, of view: NSView) -> NSPopover {
        close()
        let popover = NSPopover()
        popover.behavior = .transient
        popover.appearance = NSAppearance(named: .darkAqua)  // the app is dark whatever the system is
        popover.delegate = delegate
        popover.contentViewController = NSHostingController(rootView: MistakeCard(info: info, close: { [weak popover] in popover?.close() }).appLanguage())
        current = popover
        windowClose = view.window.map { w in
            NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: w, queue: .main) { _ in MistakePopover.close() }
        }
        popover.show(relativeTo: rect, of: view, preferredEdge: .maxY)
        return popover
    }

    /// Page turn, resize, overlay, eye, language, end of session: the anchor word is no longer where it was.
    private static func forget() {
        windowClose.map(NotificationCenter.default.removeObserver)
        windowClose = nil
        current = nil
    }

    static func close() {
        let popover = current
        forget()
        popover?.close()
    }
}

struct MistakeCard: View {
    let info: MistakeInfo
    var close: () -> Void = {}

    var heardText: LocalizedStringKey? { info.heard.isEmpty ? "Not recited" : nil }

    var body: some View {
        VStack(spacing: 4) {
            VStack(spacing: 6) {
                Text(LocalizedStringKey(info.reason.key))
                    .textCase(.uppercase)
                    .font(.caption.weight(.semibold))
                    .tracking(0.6)
                    .foregroundStyle(Theme.bad)
                Text(info.expected)
                    .font(.custom(MistakePopover.uthmaniFontName, size: 40))
                    .foregroundStyle(Theme.text)
                    .environment(\.layoutDirection, .rightToLeft)
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
            }
            HStack(spacing: 6) {
                if let heardText {
                    Text(heardText).foregroundStyle(Theme.textSecondary)
                } else {
                    Text("You said").foregroundStyle(Theme.textSecondary)
                    Text(info.heard)
                        .font(.custom(MistakePopover.uthmaniFontName, size: 22))
                        .foregroundStyle(Theme.bad)
                        .environment(\.layoutDirection, .rightToLeft)
                }
            }
            .font(.callout)
            // #66 adds "I said it right" and "Hear it" here, as buttons under this row.
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 16)
        .frame(width: 230)
        .accessibilityElement(children: .combine)
        .onExitCommand(perform: close)
    }
}
