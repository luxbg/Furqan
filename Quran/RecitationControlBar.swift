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
    var elapsed: TimeInterval = 0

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

    private var timer: Timer?

    func toggle() { isVisible.toggle() }

    func beginPreparing() {
        isPreparing = true
    }

    /// Clean revealed words / attempted (percent), and mistakes; nil until there is something to show.
    var stats: (percent: Int, mistakes: Int)? {
        guard let tracking, !tracking.committed.revealed.isEmpty || tracking.mistakeCount > 0 else { return nil }
        return (Int((tracking.accuracy * 100).rounded()), tracking.mistakeCount)
    }

    func startRecording() {
        isPreparing = false
        isRecording = true
        elapsed = 0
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

/// Bottom-docked control for live recitation transcription.
///
/// Idle it is `IdleBar` (History, mic, Settings). Recording, a `.ultraThinMaterial` rounded rectangle replaces it,
/// with the elapsed time, the live transcript, the running score and Done. Tapping the page content anywhere toggles
/// the whole control's visibility - `state.toggle()` - independent of whether a session is in progress.
struct RecitationControlBar: View {
    var state: RecitationBarState
    var onStartReciting: () -> Void
    var onStopReciting: () -> Void
    var onRevealNext: () -> Void
    var onHistory: () -> Void
    var onSettings: () -> Void

    @State private var pulse = false

    private let recordingWidth: CGFloat = 300
    private let recordingHeight: CGFloat = 120

    var body: some View {
        if state.isVisible {
            // Both halves stay in the tree and only their opacity toggles: swapping them with if/else would replace
            // the subtree in the same update as the geometry animation, which SwiftUI on macOS can silently drop.
            // The outgoing half fades out fast, the incoming one fades in after a short delay, so they never overlap.
            ZStack {
                IdleBar(isPreparing: state.isPreparing, onHistory: onHistory, onStart: start, onSettings: onSettings)
                    .opacity(state.isRecording ? 0 : 1)
                    .scaleEffect(state.isRecording ? 0.9 : 1)
                    .allowsHitTesting(!state.isRecording)
                    .accessibilityHidden(state.isRecording)
                    .animation(
                        state.isRecording
                            ? .easeOut(duration: 0.15)
                            : .easeOut(duration: 0.2).delay(0.15),
                        value: state.isRecording
                    )
                recordingContent
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                    .shadow(color: .black.opacity(0.25), radius: 16, y: 6)
                    .opacity(state.isRecording ? 1 : 0)
                    .scaleEffect(state.isRecording ? 1 : 0.9)
                    .allowsHitTesting(state.isRecording)
                    .accessibilityHidden(!state.isRecording)
                    .animation(
                        state.isRecording
                            ? .easeOut(duration: 0.2).delay(0.15)
                            : .easeOut(duration: 0.15),
                        value: state.isRecording
                    )
            }
            .padding(.bottom, 28)
            .onAppear { pulse = true }
        }
    }

    private func start() {
        guard !state.isPreparing else { return }
        state.beginPreparing()
        onStartReciting()
    }

    private var recordingContent: some View {
        VStack(spacing: 10) {
            HStack {
                Circle()
                    .fill(Color.green)
                    .frame(width: 8, height: 8)
                    .opacity(pulse ? 1 : 0.4)
                    .animation(.easeInOut(duration: 1).repeatForever(autoreverses: true), value: pulse)
                Spacer()
                Text(formattedElapsed)
                    .font(.system(size: 28, weight: .semibold, design: .rounded))
                    .foregroundStyle(.primary)
                Spacer()
                Color.clear.frame(width: 8, height: 8)
            }

            // The in-progress ASR transcript, right-aligned for Arabic text; the still-changing last word lighter.
            (Text(state.liveTranscript).foregroundStyle(.secondary)
                + Text(state.liveProvisional.isEmpty ? "" : " " + state.liveProvisional).foregroundStyle(.tertiary))
                .font(.system(size: 13))
                .lineLimit(1)
                .truncationMode(.head)
                .frame(maxWidth: .infinity, alignment: .trailing)
                .environment(\.layoutDirection, .rightToLeft)

            HStack {
                if let stats = state.stats {
                    statsText(stats)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                        .fixedSize()
                }

                Spacer()

                Button {
                    onRevealNext()
                } label: {
                    Label("Reveal", systemImage: "eye")
                        .labelStyle(.titleAndIcon)
                }
                .buttonStyle(.plain)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Color(hex: "6FB3F2"))
                .disabled(state.tracking?.phase != .tracking)
                .opacity(state.tracking?.phase == .tracking ? 1 : 0.4)
                .help("Show the next word. It counts as a mistake.")

                Spacer().frame(width: 14)

                Button("Done") {
                    state.endRecording()
                    state.beginPreparing()  // until the session has flushed: a new one can't share its model yet
                    onStopReciting()
                }
                .buttonStyle(.plain)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
        .frame(width: recordingWidth, height: recordingHeight)
    }

    private var formattedElapsed: String {
        let total = Int(state.elapsed)
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

/// "96% \u{00B7} 2 mistakes", resolved by the environment locale so it follows the app language.
func statsText(_ s: (percent: Int, mistakes: Int)) -> Text { Text("\(s.percent)% \u{00B7} \(s.mistakes) mistakes") }
