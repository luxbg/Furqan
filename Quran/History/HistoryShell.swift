import SwiftUI

/// The History overlay body: the dashboard banner (#33, #34) across the top, the session list (#32) below it, or the empty state.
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
            if Self.showsList(hasSessions: hasSessions, pending: pending) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        HistoryDashboardSlot(hasSessions: hasSessions, store: store, pending: pending, onOpenSession: onOpenSession)
                        HistorySessionListSlot(hasSessions: true, store: store, pending: pending, onStartReciting: onStartReciting, onOpen: onOpenSession)
                    }
                }
            } else {
                // Nothing to chart yet: just the invitation, centred in the overlay (#51).
                HistoryEmptyState(onStartReciting: onStartReciting).frame(maxHeight: .infinity)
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

struct HistoryEmptyState: View {
    let onStartReciting: () -> Void

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "waveform").font(.system(size: 34, weight: .light)).foregroundStyle(Theme.goldInk)
                .accessibilityHidden(true)
            Text("No recitations yet").font(.title3.weight(.semibold)).foregroundStyle(Theme.text)
            Text("After you recite, each session shows up here with its accuracy and the words you missed.")
                .font(.system(size: 14)).foregroundStyle(Theme.textSecondary).multilineTextAlignment(.center)
                .frame(maxWidth: 300)
            GoldPillButton(label: "Start reciting", action: onStartReciting).padding(.top, 6)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 20)
    }
}
