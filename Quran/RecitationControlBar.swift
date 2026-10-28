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
    var isExpanded = false

    var isRecording = false
    /// Between tapping start and the pipeline (models + mic) being ready:
    /// the button shows a spinner and the timer hasn't started.
    var isPreparing = false
    var isPaused = false
    /// Strict mode: a wrong word stays hidden until recited correctly (then shows red). Off: it shows red and the
    /// reciter moves on.
    var isStrict = true
    /// ASR front end: rolling ~29 s window cut at pauses (any length) vs. the older pause-segment engine. Swaps live.
    var isRolling = true
    var elapsed: TimeInterval = 0

    /// % of recited words that were right, and counted wrong spots (see `MistakeLedger`).
    var accuracy: Int = 100
    var mistakes: Int = 0

    /// Live in-progress Arabic ASR transcript, written to from elsewhere as
    /// recognition results stream in. Purely display data - no logic here.
    var liveTranscript: String = ""
    /// Not-yet-committed words the recognizer is sure of, shown lighter after `liveTranscript`.
    var liveProvisional: String = ""

    private var timer: Timer?

    func toggle() { isVisible.toggle() }

    func beginPreparing() {
        isPreparing = true
    }

    func startRecording() {
        isPreparing = false
        isRecording = true
        isPaused = false
        elapsed = 0
        accuracy = 100
        mistakes = 0
        startTimer()
    }

    func togglePause() {
        isPaused.toggle()
        if isPaused {
            timer?.invalidate()
        } else {
            startTimer()
        }
    }

    func endRecording() {
        isPreparing = false
        isRecording = false
        isPaused = false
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
/// A single `.ultraThinMaterial` shape backs every state - its width,
/// height and corner radius are plain computed properties driven by
/// `state`, so changing them inside `withAnimation` makes the shape itself
/// stretch (circle -> pill -> rounded rectangle) instead of cross-fading
/// between separately-shaped views. Only the content inside cross-fades.
/// Idle tap starts a recording session; the same control then shows
/// elapsed time and live accuracy/mistake stats with quiet pause/Done
/// controls. Tapping the page content anywhere toggles the whole control's
/// visibility - `state.toggle()` - independent of whether a session is in
/// progress.
struct RecitationControlBar: View {
    var state: RecitationBarState
    var onStartReciting: () -> Void
    var onStopReciting: () -> Void

    @State private var pulse = false

    private let idleSize: CGFloat = 56
    private let expandedIdleWidth: CGFloat = 190
    private let preparingWidth: CGFloat = 236
    private let recordingWidth: CGFloat = 220
    private let recordingHeight: CGFloat = 150

    private var idleLabelWidth: CGFloat {
        state.isPreparing ? preparingWidth : (state.isExpanded ? expandedIdleWidth : idleSize)
    }

    private var width: CGFloat {
        if state.isRecording { return recordingWidth }
        return idleLabelWidth
    }

    private var height: CGFloat {
        state.isRecording ? recordingHeight : idleSize
    }

    private var cornerRadius: CGFloat {
        state.isRecording ? 24 : height / 2
    }

    var body: some View {
        if state.isVisible {
            // Both idleContent and recordingContent stay in the tree at all
            // times - only their opacity toggles. Swapping them via if/else
            // instead would replace the whole subtree each time, and mixing
            // that with an ancestor's geometry animation is a known-flaky
            // combo in SwiftUI (particularly on macOS): the ancestor's
            // frame/clipShape change can silently stop animating when its
            // child's view identity changes in the same update. Content is
            // always laid out at its own final/intrinsic size (never the
            // live animating size), so it never reflows mid-animation - the
            // outer frame below is what actually animates, clipping/
            // revealing the fixed-size content underneath as it grows.
            ZStack {
                // Sequenced, not simultaneous: the outgoing piece fades out
                // fast with no delay, the incoming piece fades in slightly
                // scaled-up-from-small after a short delay, so they don't
                // sit on top of each other mid-crossfade (which read as a
                // flat double-exposure ghost rather than one thing becoming
                // another).
                idleContent
                    .opacity(state.isRecording ? 0 : 1)
                    .scaleEffect(state.isRecording ? 0.9 : 1)
                    .allowsHitTesting(!state.isRecording)
                    .animation(
                        state.isRecording
                            ? .easeOut(duration: 0.15)
                            : .easeOut(duration: 0.2).delay(0.15),
                        value: state.isRecording
                    )
                recordingContent
                    .opacity(state.isRecording ? 1 : 0)
                    .scaleEffect(state.isRecording ? 1 : 0.9)
                    .allowsHitTesting(state.isRecording)
                    .animation(
                        state.isRecording
                            ? .easeOut(duration: 0.2).delay(0.15)
                            : .easeOut(duration: 0.15),
                        value: state.isRecording
                    )
            }
            .frame(width: width, height: height)
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .shadow(color: .black.opacity(0.25), radius: 16, y: 6)
            // Tied directly to the trigger values, rather than depending on
            // every call site remembering to wrap its mutation in
            // `withAnimation` - guarantees the geometry (and the
            // idle/recording content crossfade riding along with it) always
            // animates however `isRecording`/`isExpanded` end up changing.
            .animation(.spring(response: 0.45, dampingFraction: 0.78), value: state.isRecording)
            .animation(.spring(response: 0.3, dampingFraction: 0.8), value: state.isExpanded)
            .animation(.spring(response: 0.3, dampingFraction: 0.8), value: state.isPreparing)
            .onHover { hovering in
                guard !state.isRecording else { return }
                state.isExpanded = hovering
            }
            .padding(.bottom, 28)
            .onAppear { pulse = true }
        }
    }

    private var idleContent: some View {
        Button {
            guard !state.isPreparing else { return }
            state.beginPreparing()
            onStartReciting()
        } label: {
            HStack(spacing: 8) {
                if state.isPreparing {
                    ProgressView()
                        .controlSize(.small)
                        .frame(width: 20, height: 20)
                } else {
                    Image(systemName: "mic.fill")
                        .font(.system(size: 20, weight: .medium))
                }
                if state.isExpanded || state.isPreparing {
                    Text(state.isPreparing ? "Loading\u{2026}" : "Start Reciting")
                        .font(.system(size: 15, weight: .semibold))
                        .fixedSize()
                        .transition(.opacity)
                }
            }
            .foregroundStyle(.primary)
            .frame(width: idleLabelWidth, height: idleSize)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(state.isPreparing)
        .overlay(alignment: .trailing) {
            if state.isPreparing { strictButton.padding(.trailing, 20) }
        }
    }

    private var strictButton: some View {
        Button {
            state.isStrict.toggle()
        } label: {
            Image(systemName: state.isStrict ? "checkmark.shield.fill" : "shield")
                .font(.system(size: 15, weight: .medium))
                .contentTransition(.symbolEffect(.replace))
        }
        .buttonStyle(.plain)
        .foregroundStyle(state.isStrict ? Color.primary : Color.secondary)
        .help(state.isStrict ? "Strict mode on: wrong words stay hidden" : "Strict mode off: wrong words show red, keep going")
        .animation(.spring(response: 0.3, dampingFraction: 0.8), value: state.isStrict)
    }

    private var rollingButton: some View {
        Button {
            state.isRolling.toggle()
        } label: {
            Text(state.isRolling ? "Rolling" : "Segments")
                .font(.system(size: 12, weight: .medium))
                .fixedSize()
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .help(state.isRolling ? "ASR: rolling 29 s window cut at pauses (tap for pause segments)" : "ASR: pause segments (tap for rolling window)")
    }

    private var recordingContent: some View {
        VStack(spacing: 10) {
            HStack {
                Circle()
                    .fill(state.isPaused ? Color.secondary : Color.green)
                    .frame(width: 8, height: 8)
                    .opacity(state.isPaused ? 0.6 : (pulse ? 1 : 0.4))
                    .animation(
                        state.isPaused ? nil : .easeInOut(duration: 1).repeatForever(autoreverses: true),
                        value: pulse
                    )
                Spacer()
                Text(formattedElapsed)
                    .font(.system(size: 28, weight: .semibold, design: .rounded))
                    .foregroundStyle(.primary)
                Spacer()
                Color.clear.frame(width: 8, height: 8)
            }

            Text("\(state.accuracy)% accuracy \u{00B7} \(state.mistakes) spots")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Self.statColor(accuracy: state.accuracy))

            // Quiet, secondary readout of the in-progress ASR transcript -
            // deliberately small/low-contrast and single-line so it never
            // competes with the accuracy stat above, which stays the primary
            // focus. Right-aligned for Arabic text.
            (Text(state.liveTranscript).foregroundStyle(.tertiary)
                + Text(state.liveProvisional.isEmpty ? "" : " " + state.liveProvisional).foregroundStyle(.quaternary))
                .font(.system(size: 10.5))
                .lineLimit(1)
                .truncationMode(.head)
                .frame(maxWidth: .infinity, alignment: .trailing)
                .environment(\.layoutDirection, .rightToLeft)

            HStack {
                Button {
                    state.togglePause()
                } label: {
                    Image(systemName: state.isPaused ? "play.fill" : "pause.fill")
                        .font(.system(size: 13, weight: .medium))
                        .contentTransition(.symbolEffect(.replace))
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .animation(.spring(response: 0.3, dampingFraction: 0.8), value: state.isPaused)

                Spacer()

                strictButton

                Spacer()

                rollingButton

                Spacer()

                Button("Done") {
                    state.endRecording()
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

    /// 100% = the dock's green (`Color.green`, as on the recording dot) -> 80% and
    /// below = the app's muted error red (#D9453B), blended in HSB so the middle
    /// is a clean orange/yellow rather than the muddy brown/olive of an RGB blend.
    static func statColor(accuracy: Int) -> Color {
        let t = min(1, max(0, Double(accuracy - 80) / 20))
        var green: (h: CGFloat, s: CGFloat, b: CGFloat) = (0, 0, 0)
        NSColor(Color.green).usingColorSpace(.sRGB)?.getHue(&green.h, saturation: &green.s, brightness: &green.b, alpha: nil)
        let red: (h: CGFloat, s: CGFloat, b: CGFloat) = (0.0, 0.72, 0.85)
        func mix(_ a: CGFloat, _ b: CGFloat) -> Double { Double(a + (b - a) * CGFloat(t)) }
        return Color(hue: mix(red.h, green.h), saturation: mix(red.s, green.s), brightness: mix(red.b, green.b))
    }

    private var formattedElapsed: String {
        let total = Int(state.elapsed)
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}
