import AppKit
import SwiftUI

/// The resting bar: History, the mic, Settings in one centred row. Follows the layout direction, so in Arabic History sits on the right.
struct IdleBar: View {
    /// Between tapping start (or Done) and the pipeline being ready: the mic shows a spinner, the rest waits.
    var isPreparing: Bool
    var onHistory: () -> Void
    var onStart: () -> Void
    var onSettings: () -> Void

    var body: some View {
        HStack(spacing: 14) {
            RoundIconButton(label: "History", help: "Show history (\u{2318}Y)", glyph: { HistoryGlyph() }, action: onHistory)
                .disabled(isPreparing)
            RoundIconButton(systemImage: "mic", label: "Start reciting", style: .primary, isBusy: isPreparing, action: onStart)
            RoundIconButton(systemImage: "gearshape", label: "Settings", help: "Open settings (\u{2318},)", action: onSettings)
                .disabled(isPreparing)
        }
    }
}

/// Cmd+Y and Cmd+, by physical key (kVK_ANSI_Y, kVK_ANSI_Comma), so they hold on an Arabic layout; any other modifier is not ours.
enum BarShortcut: Equatable {
    case history, settings

    init?(keyCode: UInt16, modifiers: NSEvent.ModifierFlags) {
        guard modifiers.intersection([.command, .shift, .option, .control]) == .command else { return nil }
        switch keyCode {
        case 16: self = .history
        case 43: self = .settings
        default: return nil
        }
    }
}
