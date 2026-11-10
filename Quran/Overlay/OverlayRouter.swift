import Foundation

/// What can cover the page. Session carries the id of the session shown.
enum Overlay: Equatable {
    case history
    case session(Int64)

    /// Stand-in until History lists real sessions (#32).
    static let placeholderSessionID: Int64 = 1

    /// The `QURAN_OVERLAY` launch value (DEBUG): "history" or "session".
    init?(launchValue: String?) {
        switch launchValue {
        case "history": self = .history
        case "session": self = .session(Self.placeholderSessionID)
        case let v? where v.hasPrefix("session:"): self = .session(Int64(v.dropFirst(8)) ?? Self.placeholderSessionID)
        default: return nil
        }
    }
}

/// Which overlay, if any, covers the page. Pure state: the page underneath is only ever hidden, never touched.
struct OverlayRouter: Equatable {
    private(set) var current: Overlay?

    var isOpen: Bool { current != nil }

    /// The recitation bar floats over an overlay only to stop a session. Idle, its start button would invite a tap
    /// that dismisses the overlay, so it is hidden: only Close, Back and Esc dismiss.
    func showsBar(isRecording: Bool, isPreparing: Bool) -> Bool {
        !isOpen || isRecording || isPreparing
    }

    /// Where a Session was opened from, so Back returns there: History (a row) or the page (After Done's link).
    private(set) var sessionOpenedFromHistory = false

    mutating func open(_ overlay: Overlay) {
        if case .session = overlay {
            if case .session? = current {} else { sessionOpenedFromHistory = current == .history }
        }
        current = overlay
    }

    mutating func close() { current = nil; sessionOpenedFromHistory = false }

    /// Cmd+Y: History closes if it is what is shown; from the page or a Session it opens.
    mutating func toggleHistory() {
        if current == .history { close() } else { open(.history) }
    }

    /// A session goes back to where it was opened from (History, or the page); History goes back to the page.
    mutating func back() {
        if case .session = current, sessionOpenedFromHistory { current = .history } else { current = nil }
        sessionOpenedFromHistory = false
    }

    enum KeyRoute: Equatable {
        case passThrough  // not ours: another window, or an overlay is open and the key is not Esc
        case consumed     // Esc stepped back
        case page         // no overlay: the page handles it
    }

    /// Where a key goes. Fails closed: a key from any window but ours is never touched.
    mutating func route(keyCode: UInt16, inOurWindow: Bool) -> KeyRoute {
        guard inOurWindow else { return .passThrough }
        guard isOpen else { return .page }
        guard keyCode == Self.escapeKeyCode else { return .passThrough }
        back()
        return .consumed
    }

    static let escapeKeyCode: UInt16 = 53
}
