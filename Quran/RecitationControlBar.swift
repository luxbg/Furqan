import Foundation
import Observation
#if os(macOS)
import AppKit
#endif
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

    private(set) var reciteAgain: ReciteAgain?

    var isRecording = false
    /// Between tapping start and the pipeline (models + mic) being ready:
    /// the button shows a spinner and the timer hasn't started.
    var isPreparing = false
    /// Length of the session so far (or in all, once it ended), for the session record; never drawn. Read from the clock
    /// when asked, so nothing ticks every second.
    var elapsed: TimeInterval { startedAt.map { (endedAt ?? Date()).timeIntervalSince($0) } ?? 0 }
    @ObservationIgnored private var startedAt: Date?
    /// When the session began, for its History record.
    var startDate: Date? { startedAt }

    /// What the bar shows between sessions after Done (#29). nil = the plain idle bar. A new recitation clears it.
    enum AfterDone: Equatable {
        case saving
        /// Saved: the id opens the session. `hasRecording` false = "Review" instead of "Hear and review".
        case saved(id: Int64, percent: Int, mistakes: Int, hasRecording: Bool)
        case failed(percent: Int, mistakes: Int)
        /// Nothing was recited: nothing is saved, and the chip goes by itself.
        case tooShort
    }
    var afterDone: AfterDone?
    /// The saved session the page now shows (#66): its red words can be marked correct. nil while recording and before any session.
    var reviewSession: Int64?
    /// Red words can be tapped: while a session records, and after it is saved (#66).
    var mistakesReachable: Bool { isRecording || reviewSession != nil }
    /// Red words of that session marked correct: drawn green on the page.
    var markedCorrect: Set<Int> = [] { didSet { renderStates = [:] } }
    /// Counts recitations started, so a save that finishes after a new one began does not draw its result over it.
    @ObservationIgnored private(set) var afterDoneEpoch = 0
    /// The session being saved, for History's "Saving…" row.
    var pendingSession: PendingSession?
    @ObservationIgnored private var endedAt: Date?
    /// The eye: true shows the whole page, false hides what is ahead. It never touches the score; the page reads it (#25, #26).
    var showsWholePage = false {
        didSet { renderStates = [:] }
    }
    /// The word at the hint's first step (#44): drawn blurred until the next press shows it clear.
    var blurredHint: Int? { didSet { renderStates = [:] } }

    /// The hint key (#44), only while the page hides what is ahead: the first press shows the next hidden word blurred and returns it, for
    /// the tracker to count as a mistake; the second shows it clear. Manual only.
    func hintPressed() -> Int? {
        if blurredHint != nil { blurredHint = nil; return nil }  // also with the eye on, so a blurred word can always be cleared
        guard isRecording, !showsWholePage, let t = tracking, t.phase == .tracking, let cursor = t.cursor else { return nil }
        let words = RecitationResources.database().flatWords.count
        guard let next = (cursor..<words).first(where: { [.hidden, .pending, .mistakeLive, .mistakeCommitted].contains(t.status(of: $0)) }) else { return nil }
        speechHeard()  // asking for a hint answers the stall nudge too
        blurredHint = next
        return next
    }

    /// True for a moment after the eye is tapped: the bar shows a one-line hint about the new state.
    private(set) var eyeHintVisible = false
    @ObservationIgnored private var eyeHintTask: Task<Void, Never>?

    /// True while the bar points at the eye: the reciter went quiet with the page hidden (#28). Display only; the score never reads it.
    private(set) var stallNudgeVisible = false
    @ObservationIgnored private var stall = StallNudge()
    @ObservationIgnored private var stallTask: Task<Void, Never>?
    /// Seconds on a monotonic clock; tests replace it.
    @ObservationIgnored var clock: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    #if DEBUG
    @ObservationIgnored private var nudgePinnedForReview = false
    /// QURAN_PILL=96,2,0,1: the nudge stays up for review screenshots.
    func pinStallNudgeForReview() { nudgePinnedForReview = true; stallNudgeVisible = true }
    #endif

    /// Speech was heard: the nudge goes away and the quiet period starts again.
    func speechHeard() {
        stall.restart(at: clock())
        if stallNudgeVisible { stallNudgeVisible = false }
    }

    /// Shows or hides the nudge for the clock's now: only while recording, tracking, with the page hidden and `StallNudge.silenceDelay` of quiet.
    func updateStallNudge() {
        #if DEBUG
        if nudgePinnedForReview { return }
        #endif
        let due = isRecording && !showsWholePage && tracking?.phase == .tracking && stall.isDue(at: clock())
        if due != stallNudgeVisible { stallNudgeVisible = due }
    }

    /// The eye's tap: flips the view and shows the hint for `eyeHintDuration`. Never touches the score.
    func toggleEye(hintFor eyeHintDuration: Duration = .seconds(2.5)) {
        speechHeard()  // tapping the eye answers the nudge and starts the quiet period again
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
        didSet {
            renderStates = [:]
            if reciteAgain != nil, let tracking, tracking.phase == .tracking,
               !tracking.committed.revealed.isEmpty || !tracking.committed.mistakeWords.isEmpty
                   || tracking.statuses.values.contains(.correct) {
                reciteAgain = nil
            }
            // The blurred hint was said: it shows clear, and the next press hints the next word.
            if let b = blurredHint, let cursor = tracking?.cursor, cursor > b { blurredHint = nil }
        }
    }
    /// Per-page results for `tracking`: SwiftUI asks again for every mounted page on every drag frame.
    @ObservationIgnored private var renderStates: [Int: (states: [String: Int], ahead: Int)] = [:]

    func wordStates(page: Int) -> [String: Int]? {
        let showAll = showsWholePage  // read before the cache lookup, so the page view depends on the eye even on a hit
        guard let tracking else { return nil }
        if let cached = renderStates[page] { return cached.states }
        let states = wordRenderStates(page: page, snapshot: tracking, database: RecitationResources.database(),
                                     showAll: showAll, markedCorrect: markedCorrect, blurredHint: blurredHint)
        renderStates[page] = (states, states.values.filter { $0 == WordRenderState.ahead.rawValue }.count)
        return states
    }

    /// How many words of the page are shown dimmed (masked, the eye on): counted once per result, not per view update.
    func aheadCount(page: Int) -> Int {
        _ = wordStates(page: page)
        return renderStates[page]?.ahead ?? 0
    }

    #if DEBUG
    /// QURAN_PILL=96,2: a fixed score for review screenshots, which have no microphone.
    var reviewStats: (percent: Int, mistakes: Int)?
    #endif

    func toggle() { isVisible.toggle() }

    func start(_ onStart: () -> Void) {
        guard !isPreparing else { return }
        beginPreparing()
        onStart()
    }

    func done(_ onStop: () -> Void) {
        endRecording()
        beginPreparing()  // until the session has flushed: a new one can't share its model yet
        onStop()
    }

    func beginPreparing(reciteAgain: ReciteAgain? = nil) {
        self.reciteAgain = reciteAgain
        isPreparing = true
        startFailure = nil
    }

    /// Why the last start failed (#51): shown as a toast until it is acted on, dismissed, or a new start begins.
    var startFailure: StartFailure?
    private(set) var startFailureSerial = 0
    /// Sessions whose save failed after a newer recitation began (#113). Its own toast, apart from `startFailure`, that stays until they are saved.
    var unsavedCount = 0

    /// The session could not begin: the bar goes back to idle and says why.
    func failToStart(_ failure: StartFailure) {
        endRecording()
        startFailure = failure
        startFailureSerial += 1   // the same failure again is a new toast: its timer starts over
    }

    /// The audio ended a recitation that was saved (#60): say why. Set after `done`, which clears any earlier failure.
    func interrupted(_ failure: StartFailure) {
        startFailure = failure
        startFailureSerial += 1
    }

    /// Clean revealed words / attempted (percent), and mistakes; nil until there is something to show.
    var stats: (percent: Int, mistakes: Int)? {
        #if DEBUG
        if let reviewStats { return reviewStats }
        #endif
        guard let tracking, !tracking.committed.revealed.isEmpty || tracking.mistakeCount > 0 else { return nil }
        // Words marked correct while reciting count as right, like in the saved score.
        let c = tracking.committed, fixed = markedCorrect.intersection(c.mistakeWords).count
        let attempted = c.revealed.union(c.mistakeWords).count
        let clean = c.revealed.subtracting(c.mistakeWords).count + fixed
        return (attempted == 0 ? 0 : Int((Double(clean) / Double(attempted) * 100).rounded()), tracking.mistakeCount - fixed)
    }

    /// What the pill draws: before anything was recited the score is 100% with 0 mistakes. That default is intended.
    var displayStats: (percent: Int, mistakes: Int) { stats ?? (percent: 100, mistakes: 0) }

    func startRecording(settings: AppSettings = .shared) {
        isPreparing = false
        isRecording = true
        startedAt = Date()
        endedAt = nil
        afterDone = nil
        reviewSession = nil
        markedCorrect = []
        blurredHint = nil
        afterDoneEpoch += 1
        eyeHintVisible = false
        showsWholePage = !settings.startPageHidden
        speechHeard()
        stallTask?.cancel()
        stallTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(500))
                self?.updateStallNudge()
            }
        }
    }

    func endRecording() {
        reciteAgain = nil
        isPreparing = false
        isRecording = false
        eyeHintTask?.cancel()
        eyeHintVisible = false
        stallTask?.cancel()
        stall.stop()
        stallNudgeVisible = false
        blurredHint = nil
        if startedAt != nil, endedAt == nil { endedAt = Date() }
    }
}

/// The control for live recitation: an upright column floating over the pages at the trailing edge (the left in Arabic), vertically
/// centred. It never affects the layout of the pages.
///
/// Idle it is `IdleBar` (History, mic, Settings). Recording, `RecordingPill` replaces it in the same slot (never both at once).
/// Tapping the page content anywhere toggles the whole control's visibility - `state.toggle()` - independent of whether a session is in progress.
struct RecitationControlBar: View {
    var state: RecitationBarState
    var onStartReciting: () -> Void
    var onStopReciting: () -> Void
    var onHistory: () -> Void
    var onSettings: () -> Void
    /// After Done (#29): open the saved session, retry a failed save, close the result.
    var onReview: (Int64) -> Void = { _ in }
    var onRetry: () -> Void = {}
    var onDismissResult: () -> Void = {}

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.locale) private var locale

    private var reciteAgainText: String? {
        guard let verse = state.reciteAgain?.verse else { return nil }
        let language: AppLanguage = locale.language.languageCode?.identifier == "ar" ? .arabic : .english
        let text = HistoryText(language: language, digits: AppSettings.shared.digitStyle)
        return text.s("From verse \(text.num(verse))")
    }

    private func reciteAgainChip(_ text: String) -> some View {
        Text(verbatim: text)
            .font(.system(size: 13))
            .foregroundStyle(Theme.text)
            .padding(.horizontal, 14)
            .multilineTextAlignment(.center)
            .padding(.vertical, 7)
            .frame(minHeight: 32)
            .background(Capsule().fill(Theme.surface.opacity(0.96)))
            .overlay(Capsule().strokeBorder(Theme.goldInk, lineWidth: 1))
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    var body: some View {
        if state.isVisible {
            // Only the visible half is in the tree, so VoiceOver never sees the hidden half. They cross-fade as one replaces the other.
            // The eye hint stands beside the pill, level with the eye (a guide the pill sets). It takes the width the window has left
            // and wraps in a narrow one; the pill stays where it is whether the hint shows or not.
            ZStack(alignment: .trailing) {
                if state.isRecording {
                    let stats = state.displayStats
                    HStack(alignment: .eyeCentre, spacing: 8) {
                        if state.eyeHintVisible {  // the eye's answer outranks the start-verse chip
                            EyeHint(showsWholePage: state.showsWholePage)
                                .transition(.opacity)
                        } else if let text = reciteAgainText {
                            reciteAgainChip(text)
                        } else if state.stallNudgeVisible {
                            StallChip()
                                .transition(.opacity)
                        }
                        RecordingPill(percent: stats.percent, mistakes: stats.mistakes, showsWholePage: state.showsWholePage,
                                      nudgesEye: state.stallNudgeVisible && !state.eyeHintVisible,
                                      onToggleEye: { state.toggleEye() }, onDone: { state.done(onStopReciting) })
                    }
                    .padding(.leading, Self.sideMargin)
                    .transition(swap)
                } else {
                    HStack(spacing: 8) {
                        if let text = reciteAgainText {
                            reciteAgainChip(text)
                        } else if state.afterDone == .tooShort {
                            TooShortChip().transition(.opacity)
                        }
                        VStack(spacing: 14) {
                            if state.reciteAgain == nil, let result = state.afterDone, result != .tooShort {
                                AfterDonePill(state: result, stats: state.displayStats, onReview: onReview, onRetry: onRetry, onDismiss: onDismissResult)
                                    .transition(swap)
                            }
                            IdleBar(isPreparing: state.isPreparing, onHistory: onHistory, onStart: { state.start(onStartReciting) }, onSettings: onSettings)
                        }
                    }
                    .padding(.leading, Self.sideMargin)
                    .transition(swap)
                }
            }
            .onChange(of: reciteAgainText, initial: true) { _, text in
                if let text { AccessibilityNotification.Announcement(text).post() }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: state.isRecording)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: state.afterDone)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: state.eyeHintVisible)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: state.stallNudgeVisible)
            .padding(.trailing, Self.sideMargin)
        }
    }

    /// Space between the bar and the window edge (the trailing edge, so the left in Arabic).
    static let sideMargin: CGFloat = 16

    private var swap: AnyTransition {
        reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.9))
    }
}

/// "96% \u{00B7} 2 mistakes", resolved by the environment locale so it follows the app language.
func statsText(_ s: (percent: Int, mistakes: Int)) -> Text { Text("\(s.percent)% \u{00B7} \(s.mistakes) mistakes") }


/// The line beside the pill when the reciter has gone quiet with the page hidden. Like `EyeHint` it takes no taps and VoiceOver gets it
/// as an announcement; the gold edge ties it to the pulsing eye.
struct StallChip: View {
    var body: some View {
        Text("Stuck? Tap the eye")
            .font(.system(size: 13))
            .foregroundStyle(Theme.text)
            .padding(.horizontal, 14)
            .multilineTextAlignment(.center)
            .padding(.vertical, 7)
            .frame(minHeight: 32)
            .background(Capsule().fill(Theme.surface.opacity(0.96)))
            .overlay(Capsule().strokeBorder(Theme.goldInk, lineWidth: 1))
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onAppear {
                var note = AttributedString(localized: "Stuck? Tap the eye")
                note.accessibilitySpeechAnnouncementPriority = .high
                AccessibilityNotification.Announcement(note).post()
            }
    }
}

/// The line beside the pill after the eye is tapped. Not focusable: VoiceOver gets the same words as an announcement.
struct EyeHint: View {
    var showsWholePage: Bool

    var body: some View {
        Text(showsWholePage ? "Whole page shown. Tap the eye again to hide what is ahead" : "Tap the eye to show the whole page")
            .font(.system(size: 13))
            .foregroundStyle(Theme.textSecondary)
            .padding(.horizontal, 14)
            .multilineTextAlignment(.center)
            .padding(.vertical, 7)
            .frame(minHeight: 32)
            .background(Capsule().fill(Theme.surface.opacity(0.96)))
            .overlay(Capsule().strokeBorder(Theme.raised, lineWidth: 1))
            .allowsHitTesting(false)  // the page under it keeps its taps (red words, hide the bar) while it shows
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
