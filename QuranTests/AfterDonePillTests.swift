#if os(macOS)
import AppKit
#endif
import SwiftUI
import Testing
@testable import Quran

@MainActor
struct AfterDonePillTests {
    private let states: [RecitationBarState.AfterDone] = [
        .saving, .saved(id: 1, percent: 96, mistakes: 2, hasRecording: true), .saved(id: 1, percent: 100, mistakes: 128, hasRecording: false),
        .failed(percent: 96, mistakes: 2)]

    #if os(macOS)
    private func fitting(_ state: RecitationBarState.AfterDone, _ l: AppLanguage) -> CGSize {
        let pill = AfterDonePill(state: state, stats: (96, 2), onReview: { _ in }, onRetry: {}, onDismiss: {})
        return NSHostingView(rootView: pill.environment(\.locale, l.locale).environment(\.layoutDirection, l.layoutDirection)).fittingSize
    }

    /// The result capsule is as wide as the recording pill in both languages, so idle, recording and result share one centre line.
    @Test func sameWidthAsTheRecordingPill() {
        for l in AppLanguage.allCases { for s in states {
            let size = fitting(s, l)
            #expect(size.width == RecordingPill.width && size.height < 420, "\(l) \(s): \(size)")
        } }
    }
    #endif

    @Test func stringsAreTranslated() {
        for key in ["Hear and review", "Review", "Couldn't save", "Try again", "Dismiss", "Close result", "Too short to save"] {
            let ar = String(localized: String.LocalizationValue(key), bundle: AppLanguage.arabic.bundle)
            #expect(ar != key && !ar.isEmpty, "\(key)")
        }
    }

    /// Starting a recitation drops the result of the last one.
    @Test func startingARecitationClearsTheResult() {
        let state = RecitationBarState()
        state.afterDone = .saved(id: 1, percent: 96, mistakes: 2, hasRecording: true)
        state.startRecording()
        #expect(state.afterDone == nil)
        state.endRecording()
    }
}
