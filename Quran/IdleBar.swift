import AppKit
import SwiftUI

/// The resting bar: History, the mic, Settings in one centred row (or, on the side, one column, History on top). Follows the layout
/// direction, so in a row in Arabic History sits on the right.
struct IdleBar: View {
    var axis: Axis = .horizontal
    /// Between tapping start (or Done) and the pipeline being ready: the mic shows a spinner, the rest waits.
    var isPreparing: Bool
    var onHistory: () -> Void
    var onStart: () -> Void
    var onSettings: () -> Void

    var body: some View {
        let layout: AnyLayout = axis == .vertical ? AnyLayout(VStackLayout(spacing: 14)) : AnyLayout(HStackLayout(spacing: 14))
        layout {
            RoundIconButton(label: "History", help: "Show history (\u{2318}Y)", glyph: { HistoryGlyph() }, action: onHistory)
                .disabled(isPreparing)
            RoundIconButton(systemImage: "mic", label: "Start reciting", style: .primary, isBusy: isPreparing, action: onStart)
            RoundIconButton(systemImage: "gearshape", label: "Settings", help: "Open settings (\u{2318},)", action: onSettings)
                .disabled(isPreparing)
        }
        // Upright, as wide as the recording pill, so idle and recording share one centre line and nothing jumps sideways.
        .frame(width: axis == .vertical ? RecordingPill.uprightWidth : nil)
    }
}

/// Cmd+Y and Cmd+, by the typed character (macOS types Latin for Command shortcuts on a non-Latin layout too), exactly Command:
/// Cmd+Shift+Y and the like are not ours.
enum BarShortcut: Equatable {
    case history, settings

    init?(characters: String?, modifiers: NSEvent.ModifierFlags) {
        guard modifiers.intersection([.command, .shift, .option, .control]) == .command else { return nil }
        switch characters?.lowercased() {
        case "y": self = .history
        case ",": self = .settings
        default: return nil
        }
    }

    /// Runs the shortcut and says whether the key was used. Refused (so the key goes on) while a session records or starts:
    /// it needs the page and the bar. Settings is used only if the app had a Settings window to open.
    func perform(isRecording: Bool, isPreparing: Bool, router: inout OverlayRouter, openSettings: () -> Bool) -> Bool {
        guard !isRecording, !isPreparing else { return false }
        switch self {
        case .history: router.toggleHistory(); return true
        case .settings: return openSettings()
        }
    }
}
