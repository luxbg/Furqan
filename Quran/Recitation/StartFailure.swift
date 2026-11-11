import SwiftUI

/// Why a recitation could not begin (#51). Each one shows as a toast above the bar; before this the bar flipped back with no word.
enum StartFailure: Equatable {
    case micDenied, modelMissing, micFailed

    /// What `audio.start()` threw: a refused permission is its own state, anything else is "did not start".
    static func from(audioError error: Error) -> StartFailure {
        (error as? MicrophoneCaptureError) == .permissionDenied ? .micDenied : .micFailed
    }

    var symbol: String { self == .modelMissing ? "shippingbox" : "mic.slash" }
    /// Catalog keys as plain strings, so the toast and the VoiceOver announcement read the same text.
    var titleKey: String {
        switch self {
        case .micDenied: "Microphone is off"
        case .modelMissing: "The recitation model is missing"
        case .micFailed: "The microphone didn't start"
        }
    }
    var detailKey: String {
        switch self {
        case .micDenied: "Furqan needs the microphone to hear your recitation. Turn it on in System Settings, then come back."
        case .modelMissing: "Furqan is incomplete and can't follow your recitation. Reinstall the app to get it back."
        case .micFailed: "Another app may be using it, or no input is selected. Nothing was recorded."
        }
    }
    /// The toast's one button; the bundled model has no way to be fetched, so that one has none.
    enum Action { case openSystemSettings, tryAgain }
    var action: Action? {
        switch self {
        case .micDenied: .openSystemSettings
        case .micFailed: .tryAgain
        case .modelMissing: nil
        }
    }
    var actionKey: String? {
        switch action {
        case .openSystemSettings: "Open System Settings"
        case .tryAgain: "Try again"
        case nil: nil
        }
    }
}

extension StartFailure {
    /// "Title. Detail", in the app language: what VoiceOver says when the toast appears.
    func announcement(in l: AppLanguage) -> String {
        [titleKey, detailKey].map { String(localized: String.LocalizationValue($0), bundle: l.bundle, locale: l.locale) }.joined(separator: ". ")
    }
}

/// Variant A: icon, a title and a sentence, one gold button. Announced to VoiceOver when it appears (see ContentView).
struct StartFailureToast: View {
    let failure: StartFailure
    let onAction: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: failure.symbol).font(.system(size: 16)).foregroundStyle(Theme.gold)
                .frame(width: 36, height: 36).background(Circle().fill(Theme.raised)).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(LocalizedStringKey(failure.titleKey)).font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.text)
                Text(LocalizedStringKey(failure.detailKey)).font(.system(size: 12)).foregroundStyle(Theme.textSecondary).fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let key = failure.actionKey {
                GoldPillButton(label: LocalizedStringKey(key), action: onAction)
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
