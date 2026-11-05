import AppKit
import SwiftUI

/// Native popover (arrow, transient dismissal, Esc closes) shown when a red word is tapped during a session: the word as
/// written, and what the recognizer heard. Read only: it never changes the score or the tracker.
enum MistakePopover {
    private static var current: NSPopover?

    /// KFGQPC Hafs Uthmanic script, bundled in Resources; registered for this process on first use.
    static let uthmaniFontName: String = {
        if let url = Bundle.main.url(forResource: "UthmanicHafs_V22", withExtension: "ttf") {
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        }
        return "KFGQPC HAFS Uthmanic Script"
    }()

    static func show(_ info: MistakeInfo, relativeTo rect: CGRect, of view: NSView) {
        close()
        let popover = NSPopover()
        popover.behavior = .transient
        popover.appearance = NSAppearance(named: .darkAqua)  // the app is dark whatever the system is
        popover.contentViewController = NSHostingController(rootView: MistakeCard(info: info, close: { popover.close() }).appLanguage())
        current = popover
        popover.show(relativeTo: rect, of: view, preferredEdge: .maxY)
    }

    /// Page turn, resize, end of session: the anchor word is no longer where it was.
    static func close() {
        current?.close()
        current = nil
    }
}

struct MistakeCard: View {
    let info: MistakeInfo
    var close: () -> Void = {}

    var reasonTitle: LocalizedStringKey {
        switch info.reason {
        case .wrongWord: "Wrong word"
        case .skipped: "Skipped"
        case .vowelMarks: "Vowel marks"
        }
    }

    var heardText: LocalizedStringKey? { info.heard.isEmpty ? (info.reason == .skipped ? "Not recited" : "Unclear") : nil }

    var body: some View {
        VStack(spacing: 14) {
            VStack(spacing: 6) {
                Text(reasonTitle)
                    .textCase(.uppercase)
                    .font(.caption2.weight(.semibold))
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
