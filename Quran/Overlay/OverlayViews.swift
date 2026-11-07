import SwiftUI

/// Placeholder content for the overlay router; real History (#31+) and Session (#37) replace the bodies.
struct OverlayHost: View {
    let overlay: Overlay
    let router: Binding<OverlayRouter>
    @Environment(\.layoutDirection) private var layoutDirection
    @AccessibilityFocusState private var titleFocused: Bool
    /// Height of the recitation bar floating over the bottom; content stops above it.
    let bottomInset: CGFloat
    /// Width of the side bar floating over the trailing edge (the left in Arabic); content stops before it.
    var sideInset: CGFloat = 0
    /// Driven by ContentView, so the previous focus is saved before it moves.
    let keyboardFocus: FocusState<Bool>.Binding

    var body: some View {
        Group {
            switch overlay {
            case .history: HistoryPlaceholder(router: router, titleFocused: $titleFocused)
            case .session: SessionPlaceholder(router: router, titleFocused: $titleFocused)
            }
        }
        .padding(.top, 40).padding(.leading, 48).padding(.trailing, max(48, sideInset)).padding(.bottom, max(24, bottomInset))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Theme.background)  // opaque: nothing reaches the page below
        .contentShape(Rectangle())  // and no click gets through either
        // Not .isModal: that would hide the recitation bar (a sibling) from VoiceOver; the page is hidden separately.
        .accessibilityAction(.escape) { router.wrappedValue.back() }
        // Esc itself is handled once, in ContentView's window-scoped key monitor.
        .focusable()
        .focusEffectDisabled()
        .focused(keyboardFocus)
        // VoiceOver lands on the title of whichever overlay just appeared.
        .onAppear { titleFocused = true }
        .onChange(of: overlay) { _, _ in titleFocused = true }
        #if DEBUG
        // QURAN_RTL=1: preview the mirrored layout before the Arabic localisation lands (#67).
        .environment(\.layoutDirection, ProcessInfo.processInfo.environment["QURAN_RTL"] != nil ? .rightToLeft : layoutDirection)
        #endif
    }
}

private struct OverlayHeader: View {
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

private struct HistoryPlaceholder: View {
    let router: Binding<OverlayRouter>
    let titleFocused: AccessibilityFocusState<Bool>.Binding

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            OverlayHeader(title: "History", router: router, titleFocused: titleFocused)
            Button { router.wrappedValue.open(.session(Overlay.placeholderSessionID)) } label: {
                KitRow(title: "Session", subtitle: "Placeholder session") {
                    Image(systemName: "chevron.forward").foregroundStyle(Theme.textTertiary)
                }
            }
            .buttonStyle(.plain)
            .accessibilityHint(Text("Opens the session"))
            Spacer()
        }
    }
}

private struct SessionPlaceholder: View {
    let router: Binding<OverlayRouter>
    let titleFocused: AccessibilityFocusState<Bool>.Binding

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Button { router.wrappedValue.back() } label: {
                Label("History", systemImage: "chevron.backward").font(.footnote).foregroundStyle(Theme.textSecondary)
                    .frame(minHeight: 44)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Back to history"))
            OverlayHeader(title: "Session", router: router, titleFocused: titleFocused)
            Spacer()
        }
    }
}
