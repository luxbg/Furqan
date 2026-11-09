import SwiftUI

/// The bar after Done (#29, variant A): the recording pill's shape and score circle stay, the eye and Done give way to the way into the
/// session. Saving, saved and failed share the one capsule so nothing jumps; the three idle buttons sit under it.
struct AfterDonePill: View {
    var state: RecitationBarState.AfterDone
    /// Shown while saving, when the final numbers are known to the bar but not yet to the store.
    var stats: (percent: Int, mistakes: Int)
    var onReview: (Int64) -> Void
    var onRetry: () -> Void
    var onDismiss: () -> Void
    var digitStyle: DigitStyle = AppSettings.shared.digitStyle

    @Environment(\.locale) private var locale

    var body: some View {
        VStack(spacing: RecordingPill.gap) {
            switch state {
            case .saving:
                score(stats.percent, stats.mistakes)
                ProgressView().controlSize(.small).accessibilityHidden(true)
                Text("Saving…").font(.system(size: 13)).foregroundStyle(Theme.textSecondary).accessibilityHidden(true)
            case .saved(let id, let percent, let mistakes, let hasRecording):
                score(percent, mistakes)
                Button { onReview(id) } label: {
                    Text(hasRecording ? "Hear and review" : "Review")
                        .font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.link)
                        .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                        .frame(minWidth: 44, minHeight: 44)
                }
                .buttonStyle(.plain)
                .help(Text(hasRecording ? "Hear and review" : "Review"))
                if !hasRecording { Text("No recording").font(.system(size: 12)).foregroundStyle(Theme.textTertiary).multilineTextAlignment(.center) }
                RoundIconButton(systemImage: "xmark", label: "Close result", style: .plain, action: onDismiss)
            case .failed(let percent, let mistakes):
                score(percent, mistakes)
                Text("Couldn't save").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.bad).multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                Button(action: onRetry) {
                    Text("Try again").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.link)
                        .frame(minWidth: 44, minHeight: 44)
                }
                .buttonStyle(.plain)
                RoundIconButton(systemImage: "xmark", label: "Dismiss", style: .plain, action: onDismiss)
            case .tooShort:
                EmptyView()
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, RecordingPill.gap)
        .frame(width: RecordingPill.width)
        .background(Capsule().fill(Theme.surface.opacity(0.96)).shadow(color: Theme.floatingShadow, radius: 15, y: 10))
        .overlay(Capsule().strokeBorder(Theme.raised, lineWidth: 1))
        .environment(\.locale, digitStyle.locale(from: locale))
        .accessibilityElement(children: .contain)
        .onAppear(perform: announce)
        .onChange(of: state) { announce() }
    }

    /// Same words as the recording pill: "Score, 96 percent, 2 mistakes".
    private func score(_ percent: Int, _ mistakes: Int) -> some View {
        VStack(spacing: RecordingPill.gap) {
            ScoreCircle(percent: percent)
            MistakeCount(mistakes: mistakes)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Score"))
        .accessibilityValue(Text("\(percent) percent, \(mistakes) mistakes"))
    }

    /// VoiceOver cannot see the pill appear, so it hears the outcome.
    private func announce() {
        var note: AttributedString
        switch state {
        case .saving: return
        case .saved(_, let percent, let mistakes, _): note = AttributedString(localized: "Saved. \(percent) percent, \(mistakes) mistakes")
        case .failed: note = AttributedString(localized: "Couldn't save this session")
        case .tooShort: return
        }
        note.accessibilitySpeechAnnouncementPriority = .high
        AccessibilityNotification.Announcement(note).post()
    }
}

/// "Too short to save", beside the idle bar for a moment. Takes no taps; VoiceOver gets it as an announcement.
struct TooShortChip: View {
    var body: some View {
        Text("Too short to save")
            .font(.system(size: 13)).foregroundStyle(Theme.textSecondary)
            .padding(.horizontal, 14).padding(.vertical, 7).frame(minHeight: 32)
            .multilineTextAlignment(.center)
            .background(Capsule().fill(Theme.surface.opacity(0.96)))
            .overlay(Capsule().strokeBorder(Theme.raised, lineWidth: 1))
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onAppear {
                var note = AttributedString(localized: "Too short to save")
                note.accessibilitySpeechAnnouncementPriority = .high
                AccessibilityNotification.Announcement(note).post()
            }
    }
}
