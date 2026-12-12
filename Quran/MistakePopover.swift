#if os(macOS)
import AppKit
#endif
import SwiftUI

/// Native popover (arrow, transient dismissal, Esc closes) shown when a red word is tapped during a session: the word as
/// written, and what the recognizer heard. Read only: it never changes the score or the tracker.
enum MistakePopover {
    #if os(macOS)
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
    #endif

    /// KFGQPC Hafs Uthmanic script, bundled in Resources; registered for this process on first use.
    static let uthmaniFontName: String = {
        if let url = Bundle.main.url(forResource: "UthmanicHafs_V22", withExtension: "ttf") {
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        }
        return "KFGQPC HAFS Uthmanic Script"
    }()

    #if os(macOS)
    @discardableResult
    static func show(_ info: MistakeInfo, relativeTo rect: CGRect, of view: NSView, actions: MistakeActions? = nil) -> NSPopover {
        close()
        let popover = NSPopover()
        popover.behavior = .transient
        popover.delegate = delegate
        popover.contentViewController = NSHostingController(rootView: MistakeCard(info: info, actions: actions, close: { [weak popover] in popover?.close() }).appLanguage())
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
    #else
    /// Set by the page: dismisses the card sheet.
    @MainActor static var onClose: (() -> Void)?
    @MainActor static func close() { onClose?() }
    #endif
}

/// What the popover offers once a session is saved (#66). `set(true)` = "I said it right", `set(false)` = Undo. `hear` is nil without a recording.
struct MistakeActions {
    var marked: Bool
    var set: (Bool) -> Void
    var hear: (() -> Void)?
}

struct MistakeCard: View {
    let info: MistakeInfo
    var actions: MistakeActions?
    var close: () -> Void = {}

    var heardText: LocalizedStringKey? { info.reason == .correct ? nil : info.heard.isEmpty ? "Not recited" : nil }

    var body: some View {
        VStack(spacing: 4) {
            VStack(spacing: 6) {
                Text(actions?.marked == true ? "Marked correct" : LocalizedStringKey(info.reason.key))
                    .textCase(.uppercase)
                    .font(.caption.weight(.semibold))
                    .tracking(0.6)
                    .foregroundStyle(actions?.marked == true ? Theme.good : info.reason == .correct ? Theme.textSecondary : Theme.bad)
                // The word as the mushaf draws it, not a text font.
                GlyphText(refs: GlyphPicker.word(flat: info.flat, tone: info.reason == .correct ? .normal : .red, database: RecitationResources.database()),
                          px: 40, wraps: false, accessibilityText: info.expected)
                    .frame(maxWidth: .infinity)
            }
            if !info.recent.isEmpty {
                HStack(spacing: 6) {
                    Text("You said").foregroundStyle(Theme.textSecondary)
                    Text(info.recent.joined(separator: " "))
                        .font(.custom(MistakePopover.uthmaniFontName, size: 20))
                        .foregroundStyle(info.reason == .correct ? Theme.text : Theme.bad)
                        .environment(\.layoutDirection, .rightToLeft)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                }
                .font(.callout)
            } else if let heardText {
                Text(heardText).foregroundStyle(Theme.textSecondary).font(.callout)
            }
            if let actions {
                HStack(spacing: 6) {
                    if let hear = actions.hear { pill("Hear it", Theme.text, systemImage: "play.fill", hear) }
                    if actions.marked {
                        pill("Undo", Theme.link) { actions.set(false) }
                    } else {
                        pill("I said it right", Theme.good) { actions.set(true) }
                    }
                }
                .padding(.top, 8)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 16)
        .frame(width: 230)
        .accessibilityElement(children: actions == nil ? .combine : .contain)
        #if os(macOS)
        .onExitCommand(perform: close)
        #endif
    }

    private func pill(_ key: LocalizedStringKey, _ color: Color, systemImage: String? = nil, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if let systemImage { Image(systemName: systemImage).font(.system(size: 9)) }
                Text(key).font(.system(size: 12, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.8)
            }
            .foregroundStyle(color).padding(.horizontal, 10).frame(minHeight: 30)
            .overlay(Capsule().strokeBorder(Theme.line))
        }
        .buttonStyle(.plain)
    }
}
