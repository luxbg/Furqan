import SwiftUI

/// Why a recitation could not begin (#51). Each one shows as a toast above the bar; before this the bar flipped back with no word.
enum StartFailure: Equatable {
    case micDenied, micRestricted, modelMissing, micFailed
    /// A save that failed after a newer recitation began (#113): the bar has moved on, so the failure is a toast.
    case saveFailed
    /// A start or a playback asked for while the Settings test has the microphone (#167).
    case testRunning
    /// iOS (#60): a call, Siri, a headset change or a media-services reset ended the recitation; it was saved like Done.
    case interrupted
    /// iOS: the app left the screen, where it cannot listen; saved like Done.
    case leftScreen

    /// What `audio.start()` threw: a refused permission is its own state, anything else is "did not start".
    static func from(audioError error: Error) -> StartFailure {
        switch error as? MicrophoneCaptureError {
        case .permissionDenied: .micDenied
        case .restricted: .micRestricted
        case .noInput, nil: .micFailed
        }
    }

    var symbol: String {
        switch self {
        case .modelMissing: "shippingbox"
        case .saveFailed: "exclamationmark.triangle"
        default: "mic.slash"
        }
    }
    /// Catalog keys as plain strings, so the toast and the VoiceOver announcement read the same text.
    var titleKey: String {
        switch self {
        case .micDenied: "Microphone is off"
        case .micRestricted: "Microphone is not available"
        case .modelMissing: "The recitation model is missing"
        case .micFailed: "The microphone didn't start"
        case .saveFailed: "Your last session wasn't saved"
        case .testRunning: "The Settings test is using the microphone"
        case .interrupted: "Your recitation was paused"
        case .leftScreen: "Your recitation stopped"
        }
    }
    var detailKey: String {
        switch self {
        case .micDenied: "Furqan needs the microphone to hear your recitation. Turn it on in System Settings, then come back."
        case .micRestricted: "A device policy blocks the microphone on this Mac."
        case .modelMissing: "Furqan is incomplete and can't follow your recitation. Reinstall the app to get it back."
        case .micFailed: "Another app may be using it, or no input is selected. Nothing was recorded."
        case .saveFailed: "It is kept until you try again or quit Furqan."
        case .testRunning: "Finish the test in Settings first"
        case .interrupted: "Something interrupted the microphone, such as a call or a change of headphones. What you recited is saved."
        case .leftScreen: "Furqan can't listen while it is in the background. What you recited is saved."
        }
    }
    /// The toast's one button; the bundled model has no way to be fetched, so that one has none.
    enum Action { case openSystemSettings, tryAgain, retrySave }
    var action: Action? {
        switch self {
        case .micDenied: .openSystemSettings
        case .micFailed, .interrupted, .leftScreen: .tryAgain
        case .saveFailed: .retrySave
        case .modelMissing, .micRestricted, .testRunning: nil   // nothing to press here
        }
    }
    var actionKey: String? {
        switch action {
        case .openSystemSettings: "Open System Settings"
        case .tryAgain, .retrySave: "Try again"
        case nil: nil
        }
    }
}

extension StartFailure {
    /// "Title. Detail", in the app language: what VoiceOver says when the toast appears.
    func announcement(in l: AppLanguage, retryBlocked: Bool = false) -> String {
        let reason = [titleKey, detailKey].map { String(localized: String.LocalizationValue($0), bundle: l.bundle, locale: l.locale) }.joined(separator: ". ")
        guard retryBlocked else { return reason }
        return reason + " " + String(localized: "Finish your recitation first", bundle: l.bundle, locale: l.locale)
    }
}

/// When a toast goes by itself (#51): after `duration` of undisturbed showing. The pointer over it, focus inside it, or VoiceOver
/// running all hold the clock, so a button that needs reaching stays. Time is passed in, so tests need no waiting.
struct ToastTimer {
    var duration: TimeInterval = 10
    var hovered = false, focused = false, voiceOver = false
    private var remaining: TimeInterval
    private var last: TimeInterval?

    init(duration: TimeInterval = 10) { self.duration = duration; remaining = duration }

    var isHeld: Bool { hovered || focused || voiceOver }

    /// Call on every tick with the current time; true once the toast should go.
    mutating func expired(at now: TimeInterval) -> Bool {
        if let last, !isHeld { remaining -= now - last }
        last = now
        return remaining <= 0
    }
}

/// Variant A: icon, a title and a sentence, one gold button. Announced to VoiceOver when it appears (see ContentView).
struct StartFailureToast: View {
    let failure: StartFailure
    let onAction: () -> Void
    var onExpire: () -> Void = {}
    /// False for a toast that guards unsaved work: it stays until the work is saved.
    var autoDismiss = true
    var retryBlocked = false
    /// VoiceOver is read once per toast; tests and screenshots leave it off.
    #if os(macOS)
    var voiceOverRunning: () -> Bool = { NSWorkspace.shared.isVoiceOverEnabled }
    #else
    var voiceOverRunning: () -> Bool = { UIAccessibility.isVoiceOverRunning }
    #endif

    @State private var timer = ToastTimer()
    @FocusState private var focused: Bool

    var body: some View {
        card
            .onHover { timer.hovered = $0 }
            .onChange(of: focused) { _, now in timer.focused = now }
            .task {
                timer = ToastTimer()
                while !Task.isCancelled {
                    timer.voiceOver = voiceOverRunning()
                    if autoDismiss, timer.expired(at: ProcessInfo.processInfo.systemUptime) { onExpire(); return }
                    try? await Task.sleep(for: .milliseconds(250))
                }
            }
    }

    private var card: some View {
        HStack(spacing: 12) {
            Image(systemName: failure.symbol).font(.system(size: 16)).foregroundStyle(Theme.goldInk)
                .frame(width: 36, height: 36).background(Circle().fill(Theme.raised)).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(LocalizedStringKey(failure.titleKey)).font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.text)
                Text(LocalizedStringKey(failure.detailKey)).font(.system(size: 12)).foregroundStyle(Theme.textSecondary).fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if retryBlocked {
                Text("Finish your recitation first").font(.system(size: 13)).foregroundStyle(Theme.textSecondary)
            } else if let key = failure.actionKey {
                GoldPillButton(label: LocalizedStringKey(key), action: onAction).focused($focused)
            }
        }
        .padding(14)
        .frame(width: 440)
        .background(RoundedRectangle(cornerRadius: Theme.cardRadius).fill(Theme.surface))
        .overlay(RoundedRectangle(cornerRadius: Theme.cardRadius).strokeBorder(Theme.raised, lineWidth: 1))
        .shadow(color: Theme.floatingShadow, radius: 14, y: 6)
        .accessibilityElement(children: .contain)
    }
}
