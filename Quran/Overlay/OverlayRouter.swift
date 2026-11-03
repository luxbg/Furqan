import Foundation

/// What can cover the page. Session carries the id of the session shown.
enum Overlay: Equatable {
    case history
    case session(Int64)

    /// Stand-in until History lists real sessions (#32).
    static let placeholderSessionID: Int64 = 1
}

/// Which overlay, if any, covers the page. Pure state: the page underneath is only ever hidden, never touched.
struct OverlayRouter: Equatable {
    private(set) var current: Overlay?

    var isOpen: Bool { current != nil }

    mutating func open(_ overlay: Overlay) { current = overlay }

    mutating func close() { current = nil }

    /// A session goes back to History; History goes back to the page.
    mutating func back() {
        if case .session = current { current = .history } else { current = nil }
    }

    /// A key pressed while an overlay is open. Esc steps back; true when consumed. Everything else passes through, never to the page.
    mutating func handleKey(_ keyCode: UInt16) -> Bool {
        guard isOpen, keyCode == Self.escapeKeyCode else { return false }
        back()
        return true
    }

    static let escapeKeyCode: UInt16 = 53
}
