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
    /// Length of the session so far (or in all, once it ended), for the session record; never drawn. Read from the clock
    /// when asked, so nothing ticks every second.
    var elapsed: TimeInterval { startedAt.map { (endedAt ?? Date()).timeIntervalSince($0) } ?? 0 }
    @ObservationIgnored private var startedAt: Date?
    @ObservationIgnored private var endedAt: Date?
    /// The eye: true shows the whole page, false hides what is ahead. It never touches the score; the page reads it (#25, #26).
    var showsWholePage = false {
        didSet { renderStates = [:] }
    }
    /// True for a moment after the eye is tapped: the bar shows a one-line hint about the new state.
    private(set) var eyeHintVisible = false
    @ObservationIgnored private var eyeHintTask: Task<Void, Never>?

    /// The eye's tap: flips the view and shows the hint for `eyeHintDuration`. Never touches the score.
    func toggleEye(hintFor eyeHintDuration: Duration = .seconds(2.5)) {
        showsWholePage.toggle()
        eyeHintVisible = true
        eyeHintTask?.cancel()
        eyeHintTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: eyeHintDuration)
            if !Task.isCancelled { self?.eyeHintVisible = false }
        }
    }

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
        let showAll = showsWholePage  // read before the cache lookup, so the page view depends on the eye even on a hit
        guard let tracking else { return nil }
        if let cached = renderStates[page] { return cached }
        let states = wordRenderStates(page: page, snapshot: tracking, database: RecitationResources.load().0,
                                     showAll: showAll)
        renderStates[page] = states
        return states
    }

    #if DEBUG
    /// QURAN_PILL=96,2: a fixed score for review screenshots, which have no microphone.
    var reviewStats: (percent: Int, mistakes: Int)?
    #endif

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

    /// What the pill draws: before anything was recited the score is 100% with 0 mistakes. That default is intended.
    var displayStats: (percent: Int, mistakes: Int) { stats ?? (percent: 100, mistakes: 0) }

    func startRecording(settings: AppSettings = .shared) {
        isPreparing = false
        isRecording = true
        startedAt = Date()
        endedAt = nil
        eyeHintVisible = false
        showsWholePage = !settings.startPageHidden
    }

    func endRecording() {
        isPreparing = false
        isRecording = false
        eyeHintTask?.cancel()
        eyeHintVisible = false
        if startedAt != nil, endedAt == nil { endedAt = Date() }
    }
}

/// Bottom-docked control for live recitation.
///
/// Idle it is `IdleBar` (History, mic, Settings). Recording, `RecordingPill` replaces it in the same slot (never both at once).
/// Tapping the page content anywhere toggles the whole control's visibility - `state.toggle()` - independent of whether a session is in progress.
struct RecitationControlBar: View {
    var state: RecitationBarState
    /// `.vertical`: the bar for the side strip (`PageFit.usesSideBar`), the same controls stacked.
    var axis: Axis = .horizontal
    var onStartReciting: () -> Void
    var onStopReciting: () -> Void
    var onHistory: () -> Void
    var onSettings: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if state.isVisible {
            // Only the visible half is in the tree, so the bar is as tall as what it shows (the overlay inset reads that),
            // and VoiceOver never sees the hidden half. They cross-fade as one replaces the other.
            // Horizontal: the hint sits above the pill. Upright: it sits beside the pill, level with the eye (a guide the pill sets), as an
            // overlay of the pill only, so the idle/recording cross-fade never moves anything.
            ZStack(alignment: .bottom) {
                if state.isRecording, state.eyeHintVisible, axis == .horizontal {
                    EyeHint(showsWholePage: state.showsWholePage)
                        .padding(.bottom, 88)
                        .transition(.opacity)
                }
                if state.isRecording {
                    let stats = state.displayStats
                    RecordingPill(percent: stats.percent, mistakes: stats.mistakes, showsWholePage: state.showsWholePage,
                                  onToggleEye: { state.toggleEye() }, onDone: done, axis: axis)
                        .overlay(alignment: Alignment(horizontal: .trailing, vertical: .eyeCentre)) {
                            if state.eyeHintVisible, axis == .vertical {
                                EyeHint(showsWholePage: state.showsWholePage)
                                    .padding(.trailing, RecordingPill.uprightWidth + 8)
                                    .fixedSize()
                                    .transition(.opacity)
                            }
                        }
                        .transition(swap)
                } else {
                    IdleBar(axis: axis, isPreparing: state.isPreparing, onHistory: onHistory, onStart: start, onSettings: onSettings)
                        .transition(swap)
                }
            }
            .animation(.easeOut(duration: 0.2), value: state.isRecording)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: state.eyeHintVisible)
            .padding(axis == .vertical ? .trailing : .bottom, axis == .vertical ? Self.sideMargin : Self.bottomPadding)
        }
    }

    /// Space under the bar; with the pill's height it is what the page keeps clear (`PageFit.barHeight`).
    static let bottomPadding: CGFloat = 28
    /// Side bar: space between the bar and the window edge (the trailing edge, so the left in Arabic).
    static let sideMargin: CGFloat = 16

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


/// The line above the pill after the eye is tapped. Not focusable: VoiceOver gets the same words as an announcement.
struct EyeHint: View {
    var showsWholePage: Bool

    var body: some View {
        Text(showsWholePage ? "Whole page shown. Tap the eye again to hide what is ahead" : "Tap the eye to show the whole page")
            .font(.system(size: 13))
            .foregroundStyle(Theme.textSecondary)
            .padding(.horizontal, 14)
            .frame(height: 32)
            .background(Capsule().fill(Theme.surface.opacity(0.96)))
            .overlay(Capsule().strokeBorder(Theme.raised, lineWidth: 1))
            .accessibilityHidden(true)
            .onAppear(perform: announce)
            .onChange(of: showsWholePage) { announce() }
    }

    private func announce() {
        // The new state in other words than the eye button's label (Show whole page / Hide what is ahead).
        var note = showsWholePage ? AttributedString(localized: "Every word is visible") : AttributedString(localized: "Words ahead are hidden")
        note.accessibilitySpeechAnnouncementPriority = .high
        AccessibilityNotification.Announcement(note).post()
    }
}
