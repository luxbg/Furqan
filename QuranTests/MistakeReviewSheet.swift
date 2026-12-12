#if os(macOS)
import AppKit
import SwiftUI
import Testing
@testable import Quran

/// Review sheet for PRs: the real `MistakeCard` per reason, drawn with ImageRenderer. No window, nothing on any screen, and no popover chrome (arrow, material).
/// Does nothing unless QURAN_SHOT_DIR is set.
@MainActor
struct MistakeReviewSheet {
    private func info(_ reason: MistakeInfo.Reason) throws -> MistakeInfo {
        let db = Q.database
        let flat = Q.flat(1, 2, 1)
        var s = TrackerSnapshot()
        s.phase = .tracking
        s.bound = 0
        s.statuses = [flat: .mistakeCommitted]
        s.committed.mistakeWords = [flat]
        switch reason {
        case .wrongWord: s.committed.attempts = [Attempt(flat: flat, heard: "الكتاب", start: 0, end: 1)]
        case .vowelMarks: s.committed.attempts = [Attempt(flat: flat, heard: "الحِمد", start: 0, end: 1)]
        case .skipped, .hinted, .correct: break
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
                Text("Now (#100)").font(.caption).foregroundStyle(Theme.textSecondary)
                ForEach(reasons, id: \.self) { r in panel(MistakeCard(info: try! info(r)), dark: true) }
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
#endif

@Suite struct HeardWindowTests {
    private func snapshot(_ flats: [Int]) -> TrackerSnapshot {
        var s = TrackerSnapshot()
        s.heard = flats.enumerated().map { Attempt(flat: $1, heard: "w\($1)", start: $0, end: $0 + 1) }
        return s
    }

    @Test func lastFourUpToTheWord() {
        #expect(MistakeInfo.recent(5, snapshot([1, 2, 3, 4, 5, 6])) == ["w2", "w3", "w4", "w5"])
    }

    @Test func skippedWordTakesTheWordThatSkippedIt() {
        #expect(MistakeInfo.recent(3, snapshot([1, 2, 4, 5])) == ["w1", "w2", "w4"])
    }

    @Test func notHeardYetShowsTheLastFew() {
        #expect(MistakeInfo.recent(9, snapshot([1, 2, 3, 4, 5])) == ["w2", "w3", "w4", "w5"])
    }
}
