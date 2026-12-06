import SwiftUI
#if os(iOS)
import UIKit
#endif

/// The iPhone layout (#61): one page with no frame, the bar in a glass capsule, Settings and History as full screens. Decided by the
/// device idiom, never by the platform alone: an iPad keeps the Mac layout, and so does the Mac.
enum PhoneLayout {
    static var isPhone: Bool {
        #if os(iOS)
        UIDevice.current.userInterfaceIdiom == .phone
        #else
        false
        #endif
    }

    /// Height of the strip beside the Dynamic Island / notch, 0 on a phone without one (SE) and off the phone. Read from the window, which
    /// keeps its safe area when the status bar is hidden.
    @MainActor static var band: CGFloat {
        #if os(iOS)
        guard isPhone else { return 0 }
        let top = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows).map(\.safeAreaInsets.top).max() ?? 0
        return top > 24 ? top : 0
        #else
        return 0
        #endif
    }
}

/// Our own small clock on the phone's header (the system status bar is hidden on a notch phone): the minute, in the system's 12/24 h.
struct PhoneClock: View {
    var body: some View {
        TimelineView(.everyMinute) { context in
            Text(context.date, format: .dateTime.hour().minute())
                .environment(\.locale, .autoupdatingCurrent)
                .font(.system(size: 11, weight: .semibold).monospacedDigit())
                .foregroundStyle(Theme.textSecondary)
        }
        .accessibilityHidden(true)
    }
}

/// A notch phone hides the system status bar and lets the page run under its strip; everything else is untouched.
struct PhoneTopBand: ViewModifier {
    var band: CGFloat

    func body(content: Content) -> some View {
        #if os(iOS)
        content.ignoresSafeArea(edges: band > 0 ? .top : []).statusBarHidden(band > 0)
        #else
        content
        #endif
    }
}
