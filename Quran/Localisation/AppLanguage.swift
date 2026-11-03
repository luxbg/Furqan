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
        let language = AppLanguage.resolve(stored)
        content
            .environment(\.locale, language.locale)
            .environment(\.layoutDirection, language.layoutDirection)
    }
}

extension View {
    func appLanguage() -> some View { modifier(AppLanguageModifier()) }

    /// The mushaf is laid out right-to-left by hand (offsets, facing pages), so its subtree never mirrors with the app language.
    func mushafLayout() -> some View { environment(\.layoutDirection, .leftToRight) }

    /// The pages pinned left-to-right, with `bar` over them. The overlay wraps the pinned view, so the bar follows the app language.
    func mushafStage<Bar: View>(background: Color, @ViewBuilder bar: () -> Bar) -> some View {
        mushafLayout()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
            .background(background)
            .overlay(alignment: .bottom, content: bar)
    }
}
