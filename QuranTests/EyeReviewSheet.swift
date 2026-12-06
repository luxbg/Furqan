#if os(macOS)
import AppKit
import SwiftUI
import Testing
@testable import Quran

/// Review sheet for #25: the eye's two states with the hint above the pill, English and Arabic. ImageRenderer, no window.
/// Does nothing unless QURAN_SHOT_DIR is set.
@MainActor
struct EyeReviewSheet {
    private func state(_ whole: Bool, _ caption: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(caption).font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
            VStack(spacing: 10) {
                EyeHint(showsWholePage: whole)
                RecordingPill(percent: 96, mistakes: 2, showsWholePage: whole, onToggleEye: {}, onDone: {}, digitStyle: .western)
            }
            .frame(width: 520, height: 170).background(RoundedRectangle(cornerRadius: 12).fill(Theme.background))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.raised))
        }
    }

    @Test func writeSheets() throws {
        guard let dir = ProcessInfo.processInfo.environment["QURAN_SHOT_DIR"] else { return }
        for l in AppLanguage.allCases {
            let sheet = VStack(alignment: .leading, spacing: 14) {
                state(false, "Eye off: page hidden ahead (after tapping off)")
                state(true, "Eye on: whole page shown (after tapping on)")
            }
            .padding(20).background(Color.black)
            .environment(\.locale, l.locale).environment(\.layoutDirection, l.layoutDirection)
            let renderer = ImageRenderer(content: sheet)
            renderer.scale = 2
            let cg = try #require(renderer.cgImage)
            try #require(NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: "\(dir)/eye-\(l.rawValue).png"))
        }
    }
}
#endif
