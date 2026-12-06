#if os(macOS)
import AppKit
import SwiftUI
import Testing
@testable import Quran

/// Review sheet for PRs: draws the real bar views with ImageRenderer (no window, nothing on any screen) to PNG. NSHostingView snapshots add stray edge lines to capsules.
/// Does nothing unless QURAN_SHOT_DIR is set. Hover, pressed and focus come from QURAN_FORCE_STATE, as in the app.
@MainActor
struct PillReviewSheet {
    private func row<V: View>(_ caption: String, _ v: V) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(caption).font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
            v.frame(width: 520, height: 112).background(RoundedRectangle(cornerRadius: 12).fill(Theme.background))
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.raised))
        }
    }

    private func bar(recording: Bool) -> some View {
        let s = RecitationBarState()
        s.isRecording = recording
        s.reviewStats = (96, 2)
        return RecitationControlBar(state: s, onStartReciting: {}, onStopReciting: {}, onHistory: {}, onSettings: {})
            .padding(.bottom, -8)
    }

    @Test func writeSheets() throws {
        guard let dir = ProcessInfo.processInfo.environment["QURAN_SHOT_DIR"] else { return }
        let tag = ProcessInfo.processInfo.environment["QURAN_FORCE_STATE"] ?? "rest"
        for l in AppLanguage.allCases {
            func pill(_ p: Int, _ m: Int, whole: Bool = false, digits: DigitStyle = .western) -> some View {
                RecordingPill(percent: p, mistakes: m, showsWholePage: whole, onToggleEye: {}, onDone: {}, digitStyle: digits)
            }
            let sheet = VStack(alignment: .leading, spacing: 14) {
                row("Idle bar (merged #23)", bar(recording: false))
                row("Recording: page hidden ahead, 96% and 2 mistakes", pill(96, 2))
                row("Eye on: whole page shown", pill(96, 2, whole: true))
                row("Colour stages: no mistakes, 100%", pill(100, 0))
                row("A few: 94%, 4 mistakes", pill(94, 4))
                row("Midpoint: 90%, 8 mistakes", pill(90, 8))
                row("Many: 80% and below, 25 mistakes", pill(78, 25))
                row("Long numbers: 100% and 128 mistakes", pill(100, 128))
                row("One mistake", pill(97, 1))
                if l == .arabic { row("Eastern Arabic digits (Settings)", pill(96, 2, digits: .arabicIndic)) }
            }
            .padding(20).background(Color.black)
            .environment(\.locale, l.locale).environment(\.layoutDirection, l.layoutDirection)
            let renderer = ImageRenderer(content: sheet)
            renderer.scale = 2
            let cg = try #require(renderer.cgImage)
            try #require(NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: "\(dir)/pill-\(l.rawValue)-\(tag).png"))
        }
    }
}
#endif
