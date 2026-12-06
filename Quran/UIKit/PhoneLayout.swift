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
}
