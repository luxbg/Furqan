import SwiftUI

/// Placeholder content for the overlay router; real History (#31+) and Session (#37) replace the bodies.
struct OverlayHost: View {
    let overlay: Overlay
    let router: Binding<OverlayRouter>
    @Environment(\.layoutDirection) private var layoutDirection
    @AccessibilityFocusState private var titleFocused: Bool
    @FocusState private var keyboardFocused: Bool

    /// The recitation bar floats over the bottom of the overlay; content stops above it.
    private static let barClearance: CGFloat = 120

    var body: some View {
        Group {
            switch overlay {
            case .history: HistoryPlaceholder(router: router, titleFocused: $titleFocused)
            case .session: SessionPlaceholder(router: router, titleFocused: $titleFocused)
            }
        }
        .padding(.top, 40).padding(.horizontal, 48).padding(.bottom, Self.barClearance)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Theme.background)  // opaque: nothing reaches the page below
        .contentShape(Rectangle())  // and no click gets through either
        // Not .isModal: that would hide the recitation bar (a sibling) from VoiceOver; the page is hidden separately.
        .accessibilityAction(.escape) { router.wrappedValue.back() }
        // Esc itself is handled once, in ContentView's window-scoped key monitor.
        .focusable()
        .focused($keyboardFocused)
        // Focus lands in the overlay, VoiceOver on the title, of whichever overlay just appeared.
        .onAppear { titleFocused = true; keyboardFocused = true }
        .onChange(of: overlay) { _, _ in titleFocused = true; keyboardFocused = true }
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
