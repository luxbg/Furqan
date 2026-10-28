import AppKit
import SwiftUI

/// Native popover (arrow, vibrancy, transient dismissal) shown when a red word is clicked: the word as written,
/// what the recognizer heard, and a way to overrule it.
enum MistakePopover {
    private static var current: NSPopover?

    /// KFGQPC Hafs Uthmanic script, bundled in Resources; registered for this process on first use.
    static let uthmaniFontName: String = {
        if let url = Bundle.main.url(forResource: "UthmanicHafs_V22", withExtension: "ttf") {
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        }
        return "KFGQPC HAFS Uthmanic Script"
    }()

    static func show(_ info: MistakeInfo, relativeTo rect: CGRect, of view: NSView, onNotAMistake: @escaping () -> Void) {
        current?.close()
        let popover = NSPopover()
        popover.behavior = .transient
        popover.animates = true
        popover.contentViewController = NSHostingController(rootView: MistakeCard(info: info) {
            onNotAMistake()
            popover.close()
        })
        current = popover
        popover.show(relativeTo: rect, of: view, preferredEdge: .maxY)
    }
}

struct MistakeCard: View {
    let info: MistakeInfo
    var onNotAMistake: () -> Void

    private static let red = Color(red: 0.85, green: 0.27, blue: 0.23)

    private var reasonTitle: String {
        switch info.reason {
        case .wrongWord: "Wrong word"
        case .skippedWord: "Skipped"
        case .tashkeel: "Vowel marks"
        case .addedWord: "Added word before"
        case nil: "Mistake"
        }
    }

    private var heardText: String {
        if !info.heard.isEmpty { return info.heard }
        return info.reason == .skippedWord ? "Not recited" : "Unclear"
    }

    var body: some View {
        VStack(spacing: 14) {
            VStack(spacing: 6) {
                Text(reasonTitle.uppercased())
                    .font(.caption2.weight(.semibold))
                    .tracking(0.6)
                    .foregroundStyle(Self.red)
                Text(info.expected)
                    .font(.custom(MistakePopover.uthmaniFontName, size: 40))
                    .environment(\.layoutDirection, .rightToLeft)
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
            }

            HStack(spacing: 6) {
                if info.reason != .skippedWord || !info.heard.isEmpty {
                    Text("You said")
                        .foregroundStyle(.secondary)
                }
                Text(heardText)
                    .font(info.heard.isEmpty ? .callout : .custom(MistakePopover.uthmaniFontName, size: 22))
                    .foregroundStyle(info.heard.isEmpty ? .secondary : Self.red)
                    .environment(\.layoutDirection, .rightToLeft)
            }
            .font(.callout)

            Button(action: onNotAMistake) {
                Label("Not a Mistake", systemImage: "checkmark")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
            .help("Ignore the recognizer for this word and count it as correct")
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 16)
        .frame(width: 230)
    }
}
