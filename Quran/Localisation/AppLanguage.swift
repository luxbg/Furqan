import SwiftUI

/// The app's language, chosen in Settings (#69) and independent of the system's. "system" follows the system when it
/// is a supported language, else English. Apply with `.appLanguage()` at each scene root.
enum AppLanguage: String, CaseIterable {
    case english = "en", arabic = "ar"

    static let key = "appLanguage"
    /// Stored when following the system; any value that is not a case resolves to the system language.
    static let systemRawValue = "system"

    /// Resolved from the stored choice; read by non-view code (`String(localized:bundle:)`).
    static var current: AppLanguage {
        resolve(UserDefaults.standard.string(forKey: key))
    }

    static func resolve(_ stored: String?) -> AppLanguage {
        if let stored, let l = AppLanguage(rawValue: stored) { return l }
        let match = Bundle.preferredLocalizations(from: allCases.map(\.rawValue), forPreferences: Locale.preferredLanguages)
        return match.first.flatMap(AppLanguage.init) ?? .english
    }

    /// Latin digits in Arabic too, until the digit-style setting (#69) decides.
    var locale: Locale { Locale(identifier: self == .arabic ? "ar-u-nu-latn" : rawValue) }
    var layoutDirection: LayoutDirection { self == .arabic ? .rightToLeft : .leftToRight }
    /// The language's own strings, for lookups that SwiftUI's environment locale does not reach.
    var bundle: Bundle { Bundle.main.path(forResource: rawValue, ofType: "lproj").flatMap(Bundle.init(path:)) ?? .main }
}

private struct AppLanguageModifier: ViewModifier {
    @AppStorage(AppLanguage.key) private var stored = AppLanguage.systemRawValue

    func body(content: Content) -> some View {
        #if DEBUG
        // QURAN_LANG=ar|en: the language for a review screenshot, without touching the stored setting. Views only.
        let language = ProcessInfo.processInfo.environment["QURAN_LANG"].flatMap(AppLanguage.init) ?? AppLanguage.resolve(stored)
        #else
        let language = AppLanguage.resolve(stored)
        #endif
        return content
            .environment(\.locale, language.locale)
            .environment(\.layoutDirection, language.layoutDirection)
    }
}

extension View {
    func appLanguage() -> some View { modifier(AppLanguageModifier()) }

    /// The mushaf is laid out right-to-left by hand (offsets, facing pages), so its subtree never mirrors with the app language.
    func mushafLayout() -> some View { environment(\.layoutDirection, .leftToRight) }

    /// The pages pinned left-to-right, then `overlay` (History, Session) filling the window, then `bar` on top, at the trailing edge (the left in Arabic), vertically centred.
    /// Overlay and bar sit outside the pinned subtree, so they follow the app language. `pagesHidden` hides only the pages from VoiceOver.
    func mushafStage<Overlay: View, Bar: View>(
        background: Color,
        pagesHidden: Bool = false,
        brightness: Double = 1,
        @ViewBuilder overlay: () -> Overlay,
        @ViewBuilder bar: () -> Bar
    ) -> some View {
        mushafLayout()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
            .background(background)  // a colour background also fills the safe area: the strip beside the traffic lights
            // Reading > Brightness: the pages and that strip, never History, the bar or the screen.
            .overlay { PageDimmer(brightness: brightness).ignoresSafeArea() }
            .accessibilityHidden(pagesHidden)
            .overlay(content: overlay)
            .overlay(alignment: .trailing, content: bar)
    }
}
