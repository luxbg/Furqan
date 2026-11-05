import AppKit
import SwiftUI
import Testing
@testable import Quran

/// Review sheet for PRs: the real `MistakeCard` per reason next to the first prototype's card (1c68090, rebuilt here),
/// drawn with ImageRenderer. No window, nothing on any screen, and no popover chrome (arrow, material).
/// Does nothing unless QURAN_SHOT_DIR is set.
@MainActor
struct MistakeReviewSheet {
    /// The prototype's card as it was: system colours, "Not a Mistake" button.
    private struct OldCard: View {
        let info: MistakeInfo
        private static let red = Color(red: 0.85, green: 0.27, blue: 0.23)
        var body: some View {
            VStack(spacing: 14) {
                VStack(spacing: 6) {
                    Text((info.reason == .wrongWord ? "Wrong word" : info.reason == .skipped ? "Skipped" : "Vowel marks").uppercased())
                        .font(.caption2.weight(.semibold)).tracking(0.6).foregroundStyle(Self.red)
                    Text(info.expected).font(.custom(MistakePopover.uthmaniFontName, size: 40))
                        .environment(\.layoutDirection, .rightToLeft).lineLimit(1).minimumScaleFactor(0.5)
                }
                HStack(spacing: 6) {
                    if info.reason != .skipped || !info.heard.isEmpty { Text("You said").foregroundStyle(.secondary) }
                    Text(info.heard.isEmpty ? (info.reason == .skipped ? "Not recited" : "Unclear") : info.heard)
                        .font(info.heard.isEmpty ? .callout : .custom(MistakePopover.uthmaniFontName, size: 22))
                        .foregroundStyle(info.heard.isEmpty ? .secondary : Self.red)
                        .environment(\.layoutDirection, .rightToLeft)
                }.font(.callout)
                Label("Not a Mistake", systemImage: "checkmark").frame(maxWidth: .infinity)
                    .padding(.vertical, 8).background(RoundedRectangle(cornerRadius: 8).fill(.gray.opacity(0.25)))
            }
            .padding(.horizontal, 18).padding(.vertical, 16).frame(width: 230)
        }
    }

    private func info(_ reason: MistakeInfo.Reason) throws -> MistakeInfo {
        let db = Q.database
        let flat = Q.flat(1, 2, 1)
        var s = TrackerSnapshot()
        s.committed.mistakeWords = [flat]
        switch reason {
        case .wrongWord: s.committed.attempts = [Attempt(flat: flat, heard: "الكتاب", start: 0, end: 1)]
        case .vowelMarks: s.committed.attempts = [Attempt(flat: flat, heard: "الحِمد", start: 0, end: 1)]
        case .skipped: break
        }
        return try #require(MistakeInfo(flat: flat, snapshot: s, database: db))
    }

    @Test func writeSheets() throws {
        guard let dir = ProcessInfo.processInfo.environment["QURAN_SHOT_DIR"] else { return }
        for l in AppLanguage.allCases {
            func panel<V: View>(_ v: V, dark: Bool) -> some View {
                v.background(RoundedRectangle(cornerRadius: 10).fill(dark ? Theme.surface : Color(white: 0.17)))
                    .environment(\.colorScheme, .dark)
            }
            let reasons: [MistakeInfo.Reason] = [.wrongWord, .skipped, .vowelMarks]
            let sheet = VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .top, spacing: 16) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Now (#100)").font(.caption).foregroundStyle(Theme.textSecondary)
                        ForEach(reasons, id: \.self) { r in panel(MistakeCard(info: try! info(r)), dark: true) }
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Prototype (1c68090)").font(.caption).foregroundStyle(Theme.textSecondary)
                        ForEach(reasons, id: \.self) { r in panel(OldCard(info: try! info(r)), dark: false) }
                    }
                }
            }
            .padding(20).background(Color.black)
            .environment(\.locale, l.locale).environment(\.layoutDirection, l.layoutDirection)
            let renderer = ImageRenderer(content: sheet)
            renderer.scale = 2
            let cg = try #require(renderer.cgImage)
            try #require(NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: "\(dir)/mistake-\(l.rawValue).png"))
        }
    }
}
