import SwiftUI

/// Appearance (#50, variant A): Light, Dark or Match my Mac, then the page colours of that mode, each a real mushaf page
/// cut-out. Writes straight to `AppSettings`; the reading page listens.
struct AppearancePane: View {
    var settings = AppSettings.shared
    @Environment(\.colorScheme) private var colorScheme

    private static let modes: [(value: AppearanceMode, title: LocalizedStringKey)] = [(.light, "Light"), (.dark, "Dark"), (.system, onThisDevice("Match my Mac", "Match my iPhone"))]
    private static let lightPages: [(PageShade, LocalizedStringKey)] = [(.ivory, "Ivory"), (.white, "White")]
    private static let darkPages: [(PageShade, LocalizedStringKey)] = [(.original, "Original"), (.black, "Pitch black")]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            label("Mode")
            KitSegmentedControl(options: Self.modes,
                                selection: Binding(get: { settings.appearance }, set: { settings.appearance = $0; $0.apply() }))
                .accessibilityLabel(Text("Mode"))
            switch settings.appearance {
            case .light:
                label("Page colour").padding(.top, 8)
                preview(settings.lightPage)
                cards(Self.lightPages, selected: settings.lightPage, label: "Page colour") { settings.lightPage = $0 }
                note("Each mode remembers its own page colour.")
            case .dark:
                label("Page colour").padding(.top, 8)
                preview(settings.darkPage)
                cards(Self.darkPages, selected: settings.darkPage, label: "Page colour") { settings.darkPage = $0 }
                note("Each mode remembers its own page colour.")
            case .system:
                label("Page colour when light").padding(.top, 8)
                cards(Self.lightPages, selected: settings.lightPage, label: "Page colour when light") { settings.lightPage = $0 }
                label("Page colour when dark").padding(.top, 8)
                cards(Self.darkPages, selected: settings.darkPage, label: "Page colour when dark") { settings.darkPage = $0 }
                preview(settings.pageShade(dark: colorScheme == .dark)).padding(.top, 8)
                note(onThisDevice("Follows the Light or Dark setting of your Mac.", "Follows the Light or Dark setting of your iPhone."))
            }
            note("Brightness is in Reading.")
        }
    }

    private func label(_ key: LocalizedStringKey) -> some View {
        Text(key).font(.system(size: 12.5)).foregroundStyle(Theme.textSecondary).accessibilityHidden(true)
    }

    private func note(_ key: LocalizedStringKey) -> some View {
        Text(key).font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
    }

    private func preview(_ shade: PageShade) -> some View {
        PagePreview(shade: shade, height: 150)
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.line))
            .accessibilityHidden(true)
    }

    private func cards(_ pages: [(PageShade, LocalizedStringKey)], selected: PageShade, label: LocalizedStringKey, pick: @escaping (PageShade) -> Void) -> some View {
        HStack(alignment: .top, spacing: 10) {
            ForEach(pages, id: \.0) { shade, title in
                OptionCard(selected: selected == shade, title: title, minHeight: 100, pick: { pick(shade) }) {
                    PagePreview(shade: shade, height: 52)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.line))
                        .padding(.bottom, 4)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(label))
    }
}

/// A few glyphs of a page (the first two ayahs of page 1 unless told otherwise), drawn by the page renderer's paint rules (real mushaf glyphs) on the shade's background.
struct PagePreview: View {
    let shade: PageShade
    let height: CGFloat
    var page = 1
    /// SVG group ids: lines or words.
    var groups = ["md-line-07", "md-line-08"]
    @State var loaded: SVGScene?

    var body: some View {
        Canvas { ctx, size in
            guard let scene = loaded ?? PageScenes.cached(page: page) else { return }
            PageRenderer.drawLines(ctx, scene: scene, lines: groups, in: CGRect(origin: .zero, size: size).insetBy(dx: 8, dy: 6), shade: shade)
        }
        .frame(maxWidth: .infinity, minHeight: height, maxHeight: height)
        .background(shade.background)
        .environment(\.layoutDirection, .leftToRight)  // a picture of the page: nothing mirrors
        .task { loaded = await PageScenes.request(page: page, priority: .userInitiated).value }
    }
}
