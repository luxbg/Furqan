import SwiftUI

/// General (#69): language and digit style as option cards, plus a sample row. Both write straight to `AppSettings`, so the
/// app language (`.appLanguage()` reads the same key) and the digits change at once.
struct GeneralPane: View {
    var settings = AppSettings.shared
    @Environment(\.locale) private var locale

    /// The language the window is in now (the environment follows the setting), also under QURAN_LANG.
    private var shownLanguage: AppLanguage { locale.language.languageCode?.identifier == "ar" ? .arabic : .english }

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            section("Language", note: "The language changes at once and flips the layout for Arabic. Quran pages always read right to left.") {
                cards {
                    card(selected: settings.language == nil, title: onThisDevice("Same as my Mac", "Same as my iPhone"), subtitle: "Currently \(AppLanguage.resolve(nil).nativeName)") {
                        Image(systemName: PhoneLayout.isPhone ? "iphone" : "desktopcomputer").font(.system(size: 26))
                    } pick: { settings.language = nil }
                    card(selected: settings.language == .english, verbatimTitle: "English", subtitle: "Left to right") {
                        Text(verbatim: "Aa")
                    } pick: { settings.language = .english }
                    card(selected: settings.language == .arabic, verbatimTitle: "العربية", subtitle: "Right to left") {
                        Text(verbatim: "عر")
                    } pick: { settings.language = .arabic }
                }
                .accessibilityLabel(Text("Language"))
            }
            section("Numbers", note: "Digits in scores and dates, in Arabic. Quran page numbers always use ٠١٢٣.") {
                cards {
                    card(selected: settings.digitStyle == .western, title: "Western digits", subtitle: nil) {
                        Text(verbatim: "0123")
                    } pick: { settings.digitStyle = .western }
                    card(selected: settings.digitStyle == .arabicIndic, title: "Arabic-Indic digits", subtitle: nil) {
                        Text(verbatim: "٠١٢٣")
                    } pick: { settings.digitStyle = .arabicIndic }
                }
                .accessibilityLabel(Text("Numbers"))
            }
            preview
        }
    }

    /// Digits only change in Arabic, so the sample is always Arabic; the English window says so (#145).
    private var preview: some View {
        let p = DigitPreview(language: .arabic, digits: settings.digitStyle)
        return HStack(spacing: 18) {
            Text(shownLanguage == .arabic ? "Preview" : "Preview in Arabic").foregroundStyle(Theme.textSecondary)
            HStack(spacing: 18) {
                Text("Page \(p.page)")
                Text("Score \(p.score)")
                Text(p.dateText)
            }
            .environment(\.locale, AppLanguage.arabic.locale)
            .environment(\.layoutDirection, .rightToLeft)
            Spacer(minLength: 0)
        }
        .font(.system(size: 13.5)).foregroundStyle(Theme.text)
        .padding(.horizontal, 16).frame(minHeight: 48)
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.line, style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
        .accessibilityElement(children: .combine)
    }

    private func section<C: View>(_ title: LocalizedStringKey, note: LocalizedStringKey, @ViewBuilder content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.system(size: 12.5)).foregroundStyle(Theme.textSecondary).accessibilityHidden(true)
            content()
            Text(note).font(.system(size: 12)).foregroundStyle(Theme.textSecondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func cards<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        HStack(alignment: .top, spacing: 10) { content() }.accessibilityElement(children: .contain)
    }

    private func card<G: View>(selected: Bool, title: LocalizedStringKey? = nil, verbatimTitle: String? = nil, subtitle: LocalizedStringKey?,
                               @ViewBuilder glyph: () -> G, pick: @escaping () -> Void) -> some View {
        Button(action: pick) {
            KitCard(selected: selected) {
                VStack(alignment: .leading, spacing: 4) {
                    glyph().font(.system(size: 28, weight: .medium)).foregroundStyle(Theme.text).frame(height: 34).accessibilityHidden(true)
                    Group { if let title { Text(title) } else { Text(verbatim: verbatimTitle ?? "") } }
                        .font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Theme.text)
                    if let subtitle { Text(subtitle).font(.system(size: 12)).foregroundStyle(Theme.textSecondary) }
                }
                .padding(14)
                .frame(maxWidth: .infinity, minHeight: subtitle == nil ? 92 : 104, alignment: .topLeading)
                .overlay(alignment: .topTrailing) {
                    if selected {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.goldInk).padding(12).accessibilityHidden(true)
                    }
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

extension AppLanguage {
    /// The language's own name, never translated.
    var nativeName: String { self == .arabic ? "العربية" : "English" }
}
