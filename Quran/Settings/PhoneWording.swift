import SwiftUI

/// Settings words that name the device: "Mac" in the Mac and iPad layout, "iPhone" on the phone.
func onThisDevice(_ mac: LocalizedStringKey, _ phone: LocalizedStringKey) -> LocalizedStringKey { PhoneLayout.isPhone ? phone : mac }
