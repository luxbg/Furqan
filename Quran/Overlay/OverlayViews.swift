import SwiftUI

/// Placeholder content for the overlay router; real History (#31+) and Session (#37) replace the bodies.
struct OverlayHost: View {
    let overlay: Overlay
    let router: Binding<OverlayRouter>
    @Environment(\.layoutDirection) private var layoutDirection

    var body: some View {
        Group {
            switch overlay {
            case .history: HistoryPlaceholder(router: router)
            case .session(let id): SessionPlaceholder(id: id, router: router)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Theme.background)  // opaque: nothing reaches the page below
        .accessibilityAddTraits(.isModal)
        #if DEBUG
        // QURAN_RTL=1: preview the mirrored layout before the Arabic localisation lands (#67).
        .environment(\.layoutDirection, ProcessInfo.processInfo.environment["QURAN_RTL"] != nil ? .rightToLeft : layoutDirection)
        #endif
    }
}

private struct HistoryPlaceholder: View {
    let router: Binding<OverlayRouter>

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("History").font(.system(size: 26, weight: .semibold)).foregroundStyle(Theme.text)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                RoundIconButton(systemImage: "xmark", label: "Close history", style: .plain) { router.wrappedValue.close() }
            }
            Button { router.wrappedValue.open(.session(1)) } label: {
                KitRow(title: "Session", subtitle: "Placeholder session") {
                    Image(systemName: "chevron.forward").foregroundStyle(Theme.textTertiary)
                }
            }
            .buttonStyle(.plain)
            .accessibilityHint(Text("Opens the session"))
            Spacer()
        }
        .padding(.top, 40).padding(.horizontal, 48).padding(.bottom, 24)
    }
}

private struct SessionPlaceholder: View {
    let id: Int64
    let router: Binding<OverlayRouter>

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Button { router.wrappedValue.back() } label: {
                Label("History", systemImage: "chevron.backward").font(.system(size: 13)).foregroundStyle(Theme.textSecondary)
                    .frame(minHeight: 44)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Back to history"))
            Text("Session").font(.system(size: 26, weight: .semibold)).foregroundStyle(Theme.text)
                .accessibilityAddTraits(.isHeader)
            Spacer()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 40).padding(.horizontal, 56).padding(.bottom, 24)
    }
}
