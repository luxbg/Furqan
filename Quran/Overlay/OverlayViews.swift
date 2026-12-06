import SwiftUI

/// Hosts the overlays: History is the shell (#31); Session is the detail screen (#37).
struct OverlayHost: View {
    let overlay: Overlay
    let router: Binding<OverlayRouter>
    @Environment(\.layoutDirection) private var layoutDirection
    @AccessibilityFocusState private var titleFocused: Bool
    /// Width of the recitation bar floating over the trailing edge (the left in Arabic); content stops before it.
    let sideInset: CGFloat
    /// Driven by ContentView, so the previous focus is saved before it moves.
    let keyboardFocus: FocusState<Bool>.Binding
    /// The empty state's Start reciting: closes the overlay and starts a session.
    var onStartReciting: () -> Void = {}
    /// Read when History appears; the store is not watched, since nothing records while the overlay is open.
    @State private var hasSessions = false
    @State private var store: SessionStore?
    /// A session still being saved after Stop (set by whoever ends the recording); its placeholder row leads the list.
    var pendingSession: PendingSession?
    var canReciteAgain = false
    private var phone: Bool { PhoneLayout.isPhone }
    var onReciteAgain: (Int) -> Void = { _ in }

    /// The overlay's usual 48 pt side padding, or the bar's clearance when that is wider.
    static func trailingPadding(sideInset: CGFloat) -> CGFloat { max(48, sideInset) }

    private static var debugPending: PendingSession? {
        #if DEBUG
        HistoryFixtures.pending()
        #else
        nil
        #endif
    }

    private static func openStore() -> SessionStore? {
        #if DEBUG
        HistoryFixtures.store() ?? (try? SessionStore())
        #else
        try? SessionStore()
        #endif
    }

    private func refreshHasSessions() {
        if case .session = overlay, store == nil { store = Self.openStore() }
        guard overlay == .history else { return }
        #if DEBUG
        store = HistoryFixtures.store() ?? (try? SessionStore())
        #else
        store = try? SessionStore()
        #endif
        hasSessions = HistoryShell.hasSessions(in: store)
    }

    var body: some View {
        Group {
            switch overlay {
            case .history: HistoryShell(router: router, titleFocused: $titleFocused, hasSessions: hasSessions, onStartReciting: onStartReciting,
                                  store: store, pending: pendingSession ?? Self.debugPending, onOpenSession: { router.wrappedValue.open(.session($0)) })
            case .session(let id): SessionDetailScreen(router: router, titleFocused: $titleFocused, store: store, id: id,
                                                       fromHistory: router.wrappedValue.sessionOpenedFromHistory,
                                                       canReciteAgain: canReciteAgain, onReciteAgain: onReciteAgain)
            }
        }
        .padding(.top, phone ? 8 + PhoneLayout.band : 40).padding(.leading, phone ? 16 : 48).padding(.trailing, phone ? 16 : Self.trailingPadding(sideInset: sideInset)).padding(.bottom, phone ? 8 : 24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background { Theme.background.ignoresSafeArea(edges: phone ? .all : []) }  // opaque: nothing reaches the page below; on the phone it is the whole screen
        .contentShape(Rectangle())  // and no click gets through either
        // Not .isModal: that would hide the recitation bar (a sibling) from VoiceOver; the page is hidden separately.
        .accessibilityAction(.escape) { router.wrappedValue.back() }
        // Esc itself is handled once, in ContentView's window-scoped key monitor.
        .focusable()
        .focusEffectDisabled()
        .focused(keyboardFocus)
        // VoiceOver lands on the title of whichever overlay just appeared.
        .onAppear { titleFocused = true; refreshHasSessions() }
        .onChange(of: overlay) { _, _ in titleFocused = true; refreshHasSessions() }
        .onChange(of: pendingSession) { refreshHasSessions() }  // the session just saved is now in the store
        #if DEBUG
        // QURAN_RTL=1: preview the mirrored layout before the Arabic localisation lands (#67).
        .environment(\.layoutDirection, ProcessInfo.processInfo.environment["QURAN_RTL"] != nil ? .rightToLeft : layoutDirection)
        #endif
    }
}

struct OverlayHeader: View {
    let title: LocalizedStringKey
    let router: Binding<OverlayRouter>
    let titleFocused: AccessibilityFocusState<Bool>.Binding

    var body: some View {
        HStack {
            Text(title).font(.title.weight(.semibold)).foregroundStyle(Theme.text)
                .accessibilityAddTraits(.isHeader)
                .accessibilityFocused(titleFocused)
            Spacer()
            RoundIconButton(systemImage: "xmark", label: "Close", style: .plain) { router.wrappedValue.close() }
        }
    }
}
