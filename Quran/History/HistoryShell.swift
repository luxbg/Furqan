import SwiftUI

/// The History overlay body: session list on the leading side, dashboard column on the trailing side.
/// Narrow windows stack the dashboard above the list. Content: #32 fills `HistorySessionListSlot`,
/// #33/#34 fill `HistoryDashboardSlot`. This view only decides where they sit and shows the empty state.
struct HistoryShell: View {
    let router: Binding<OverlayRouter>
    let titleFocused: AccessibilityFocusState<Bool>.Binding
    let hasSessions: Bool
    let onStartReciting: () -> Void
    /// Where the list reads from; nil counts as no sessions.
    var store: SessionStore?
    /// A session still being saved after Stop; its placeholder row leads the list.
    var pending: PendingSession?
    var onOpenSession: (Int64) -> Void = { _ in }

    static let dashboardWidth: CGFloat = 340
    static let columnGap: CGFloat = 20
    /// Below this the two columns no longer fit side by side (list needs about 300 pt next to the 340 pt dashboard).
    static let narrowBreakpoint: CGFloat = 640

    static func isNarrow(width: CGFloat) -> Bool { width < narrowBreakpoint }

    /// True when the store holds at least one session. A store that cannot be opened counts as none.
    static func hasSessions(in store: SessionStore?) -> Bool {
        guard let rows = try? store?.sessions(limit: 1) else { return false }
        return !rows.isEmpty
    }

    /// The list (not the empty state) shows when there are sessions or one is being saved: the very first session needs its Saving row.
    static func showsList(hasSessions: Bool, pending: PendingSession?) -> Bool { hasSessions || pending != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            OverlayHeader(title: "History", router: router, titleFocused: titleFocused)
            GeometryReader { geo in
                if Self.isNarrow(width: geo.size.width) {
                    ScrollView {
                        VStack(alignment: .leading, spacing: Self.columnGap) {
                            HistoryDashboardSlot(hasSessions: hasSessions)
                            HistorySessionListSlot(hasSessions: Self.showsList(hasSessions: hasSessions, pending: pending), store: store, pending: pending, onStartReciting: onStartReciting, onOpen: onOpenSession)
                        }
                        .frame(maxWidth: .infinity, alignment: .top)
                    }
                } else {
                    HStack(alignment: .top, spacing: Self.columnGap) {
                        ScrollView { HistorySessionListSlot(hasSessions: Self.showsList(hasSessions: hasSessions, pending: pending), store: store, pending: pending, onStartReciting: onStartReciting, onOpen: onOpenSession) }
                        ScrollView { HistoryDashboardSlot(hasSessions: hasSessions) }
                            .frame(width: Self.dashboardWidth)
                    }
                }
            }
        }
    }
}

/// The grouped session list (#32); with no sessions it shows the empty state.
struct HistorySessionListSlot: View {
    let hasSessions: Bool
    var store: SessionStore?
    var pending: PendingSession?
    let onStartReciting: () -> Void
    var onOpen: (Int64) -> Void = { _ in }

    var body: some View {
        Group {
            if hasSessions, let store {
                HistorySessionList(store: store, pending: pending, onOpen: onOpen)
            } else if hasSessions {
                Color.clear.frame(height: 1)
            } else {
                HistoryEmptyState(onStartReciting: onStartReciting)
            }
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Sessions"))
    }
}

/// Where #33 (streak) and #34 (accuracy chart) put their cards. Empty until then; with no sessions it explains when it fills.
struct HistoryDashboardSlot: View {
    let hasSessions: Bool

    var body: some View {
        Group {
            if hasSessions {
                Color.clear.frame(height: 1)  // #33, #34: dashboard cards go here
            } else {
                Text("Your streak and accuracy appear after your first session.")
                    .font(.system(size: 13)).foregroundStyle(Theme.textTertiary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
                    .background(RoundedRectangle(cornerRadius: Theme.cardRadius).strokeBorder(Theme.line, style: StrokeStyle(lineWidth: 1, dash: [4, 4])))
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Progress"))
    }
}

struct HistoryEmptyState: View {
    let onStartReciting: () -> Void

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "clock").font(.system(size: 40, weight: .light)).foregroundStyle(Theme.textTertiary)
                .accessibilityHidden(true)
            Text("No sessions yet").font(.title3.weight(.semibold)).foregroundStyle(Theme.text)
            Text("Recite a few verses and each session will show up here, with a score and your mistakes.")
                .font(.system(size: 14)).foregroundStyle(Theme.textSecondary).multilineTextAlignment(.center)
                .frame(maxWidth: 300)
            GoldPillButton(label: "Start reciting", action: onStartReciting).padding(.top, 6)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 60)
    }
}
