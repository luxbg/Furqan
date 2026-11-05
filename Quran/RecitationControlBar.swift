import Foundation
import Observation
import AppKit
import SwiftUI

/// Visibility/recording state for the bottom recitation control. Owned by
/// `ContentView` via `@State` and shared with `RecitationControlBar`.
///
/// `isVisible` is purely a chrome-visibility toggle (tapping the page
/// content hides/shows the control) and is orthogonal to `isRecording` -
/// hiding the control never ends a session; only `endRecording()` does.
@Observable
final class RecitationBarState {
    var isVisible = true

    var isRecording = false
    /// Between tapping start and the pipeline (models + mic) being ready:
    /// the button shows a spinner and the timer hasn't started.
    var isPreparing = false
    /// Tracked for the session record; never drawn.
    var elapsed: TimeInterval = 0
    /// The eye: true shows the whole page, false hides what is ahead. It never touches the score; the page reads it (#25, #26).
    var showsWholePage = false

    /// Live in-progress Arabic ASR transcript, written to from elsewhere as
    /// recognition results stream in. Purely display data - no logic here.
    var liveTranscript: String = ""
    /// Not-yet-committed words the recognizer is sure of, shown lighter after `liveTranscript`.
    var liveProvisional: String = ""

    /// The tracker's latest state; nil before the first session, when the pages show plain text.
    var tracking: TrackerSnapshot? {
        didSet { renderStates = [:] }
    }
    /// Per-page results for `tracking`: SwiftUI asks again for every mounted page on every drag frame.
    @ObservationIgnored private var renderStates: [Int: [String: Int]] = [:]

    func wordStates(page: Int) -> [String: Int]? {
        guard let tracking else { return nil }
        if let cached = renderStates[page] { return cached }
        let states = wordRenderStates(page: page, snapshot: tracking, database: RecitationResources.load().0)
        renderStates[page] = states
        return states
    }

    #if DEBUG
    /// QURAN_PILL=96,2: a fixed score for review screenshots, which have no microphone.
    var reviewStats: (percent: Int, mistakes: Int)?
    #endif

    private var timer: Timer?

    func toggle() { isVisible.toggle() }

    func beginPreparing() {
        isPreparing = true
    }

    /// Clean revealed words / attempted (percent), and mistakes; nil until there is something to show.
    var stats: (percent: Int, mistakes: Int)? {
        #if DEBUG
        if let reviewStats { return reviewStats }
        #endif
        guard let tracking, !tracking.committed.revealed.isEmpty || tracking.mistakeCount > 0 else { return nil }
        return (Int((tracking.accuracy * 100).rounded()), tracking.mistakeCount)
    }

    func startRecording() {
        isPreparing = false
        isRecording = true
        elapsed = 0
        showsWholePage = !AppSettings.shared.startPageHidden
        startTimer()
    }

    func endRecording() {
        isPreparing = false
        isRecording = false
        timer?.invalidate()
        timer = nil
    }

    private func startTimer() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            self?.elapsed += 1
        }
    }

    deinit { timer?.invalidate() }
}

/// Bottom-docked control for live recitation.
///
/// Idle it is `IdleBar` (History, mic, Settings). Recording, `RecordingPill` replaces it in the same slot (never both at once).
/// Tapping the page content anywhere toggles the whole control's visibility - `state.toggle()` - independent of whether a session is in progress.
struct RecitationControlBar: View {
    var state: RecitationBarState
    var onStartReciting: () -> Void
    var onStopReciting: () -> Void
    var onHistory: () -> Void
    var onSettings: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if state.isVisible {
            // Only the visible half is in the tree, so the bar is as tall as what it shows (the overlay inset reads that),
            // and VoiceOver never sees the hidden half. They cross-fade as one replaces the other.
            ZStack(alignment: .bottom) {
                if state.isRecording {
                    let stats = state.stats ?? (percent: 100, mistakes: 0)
                    RecordingPill(percent: stats.percent, mistakes: stats.mistakes, showsWholePage: state.showsWholePage,
                                  onToggleEye: { state.showsWholePage.toggle() }, onDone: done)
                        .transition(swap)
                } else {
                    IdleBar(isPreparing: state.isPreparing, onHistory: onHistory, onStart: start, onSettings: onSettings)
                        .transition(swap)
                }
            }
            .animation(.easeOut(duration: 0.2), value: state.isRecording)
            .padding(.bottom, 28)
        }
    }

    private var swap: AnyTransition {
        reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.9))
    }

    private func start() {
        guard !state.isPreparing else { return }
        state.beginPreparing()
        onStartReciting()
    }

    private func done() {
        state.endRecording()
        state.beginPreparing()  // until the session has flushed: a new one can't share its model yet
        onStopReciting()
    }
}

/// "96% \u{00B7} 2 mistakes", resolved by the environment locale so it follows the app language.
func statsText(_ s: (percent: Int, mistakes: Int)) -> Text { Text("\(s.percent)% \u{00B7} \(s.mistakes) mistakes") }
