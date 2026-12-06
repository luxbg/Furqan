#if os(macOS)
import AppKit
#endif
import SwiftUI

/// The resting bar: History, the mic, Settings in one column at the window's side, History on top. Hit targets are 52 pt (History,
/// Settings) and 68 pt (mic), above the 44 pt minimum; they may need to grow for fingers on a phone later.
struct IdleBar: View {
    /// Between tapping start (or Done) and the pipeline being ready: the mic shows a spinner, the rest waits.
    var isPreparing: Bool
    var onHistory: () -> Void
    var onStart: () -> Void
    var onSettings: () -> Void

    var body: some View {
        VStack(spacing: 14) {
            RoundIconButton(label: "History", help: "Show history (\u{2318}Y)", glyph: { HistoryGlyph() }, action: onHistory)
                .disabled(isPreparing)
            RoundIconButton(systemImage: "mic", label: "Start reciting", style: .primary,
                            help: MicUse.shared.testBusy ? "The Settings test is using the microphone" : nil, isBusy: isPreparing, action: onStart)
                .disabled(MicUse.shared.testBusy)
            RoundIconButton(systemImage: "gearshape", label: "Settings", help: "Open settings (\u{2318},)", action: onSettings)
                .disabled(isPreparing)
        }
        // As wide as the recording pill, so idle and recording share one centre line and nothing jumps sideways.
        .frame(width: PhoneLayout.isPhone ? 48 : RecordingPill.width)
        .modifier(PhoneCapsule())
    }
}

/// The phone's bar (#61, design A): the same round buttons in one slim glass capsule. Nothing on the Mac or iPad.
struct PhoneCapsule: ViewModifier {
    func body(content: Content) -> some View {
        if PhoneLayout.isPhone {
            content.padding(5)
                .background(Capsule().fill(.ultraThinMaterial))
                .overlay(Capsule().strokeBorder(Theme.line, lineWidth: 1))
        } else {
            content
        }
    }
}

/// Cmd+Y and Cmd+, by the typed character, exactly Command: Cmd+Shift+Y and the like are not ours. When the layout types a non-Latin
/// character (an Arabic input source), the physical key decides (ANSI Y, comma). A Latin character always wins over the key position,
/// so QWERTZ's Cmd+Z (the key at ANSI Y) stays Undo.
#if os(macOS)
enum BarShortcut: Equatable {
    case history, settings

    init?(characters: String?, keyCode: UInt16? = nil, modifiers: NSEvent.ModifierFlags) {
        guard modifiers.intersection([.command, .shift, .option, .control]) == .command else { return nil }
        switch characters?.lowercased() {
        case "y": self = .history
        case ",": self = .settings
        case let c? where !c.isEmpty && !c.unicodeScalars.contains(where: Self.isLatin):
            switch keyCode {
            case 16: self = .history   // kVK_ANSI_Y
            case 43: self = .settings  // kVK_ANSI_Comma
            default: return nil
            }
        default: return nil
        }
    }

    enum SpaceAction: Equatable {
        case passThrough, consume, toggle
    }

    static func keepsSpace(_ responder: NSResponder?) -> Bool {
        responder is MistakeKey || responder is NSText || responder is NSControl
    }

    static func space(modifiers: NSEvent.ModifierFlags, canToggle: Bool, popoverOpen: Bool, hasFocus: Bool, isRepeat: Bool) -> SpaceAction {
        guard modifiers.intersection([.command, .shift, .option, .control, .function]).isEmpty,
              canToggle, !popoverOpen, !hasFocus else { return .passThrough }
        return isRepeat ? .consume : .toggle
    }

    /// The hint key (#44): plain H, by the same rule (an Arabic layout falls back to the key at ANSI H). Shift and Option are left alone.
    static func isHint(characters: String?, keyCode: UInt16, modifiers: NSEvent.ModifierFlags) -> Bool {
        guard modifiers.intersection([.command, .shift, .option, .control]).isEmpty, let c = characters?.lowercased(), !c.isEmpty else { return false }
        return c == "h" || (!c.unicodeScalars.contains(where: isLatin) && keyCode == 4)  // kVK_ANSI_H
    }

    /// Latin script: ASCII, Latin-1, Latin Extended A/B and Extended Additional. A Turkish ö on the comma key is Latin, so the key
    /// position does not decide; only a layout typing another script (Arabic) falls back to the key.
    private static func isLatin(_ s: Unicode.Scalar) -> Bool {
        s.isASCII || (0xA0...0x24F).contains(s.value) || (0x1E00...0x1EFF).contains(s.value)
    }

    /// Runs the shortcut and says whether the key was used. Refused (so the key goes on) while a session records or starts:
    /// it needs the page and the bar. Settings is used only if the app had a Settings window to open.
    func perform(isRecording: Bool, isPreparing: Bool, isRepeat: Bool, router: inout OverlayRouter, openSettings: () -> Bool) -> Bool {
        guard !isRecording, !isPreparing else { return false }
        switch self {
        case .history:
            if !isRepeat { router.toggleHistory() }
            return true
        case .settings: return openSettings()
        }
    }
}
#endif
