import SwiftUI

/// Appearance (#50, variant C): the page colour as three cards, each a real mushaf page cut-out in that shade, under a larger preview.
/// Writes straight to `AppSettings`; the reading page listens.
struct AppearancePane: View {
    var settings = AppSettings.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Page colour").font(.system(size: 12.5)).foregroundStyle(Theme.textSecondary).accessibilityHidden(true)
            PagePreview(shade: settings.pageShade, height: 170)
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.line))
                .accessibilityHidden(true)
            HStack(alignment: .top, spacing: 10) {
                card(.charcoal, "Charcoal")
                card(.warm, "Warm")
                card(.black, "Black")
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(Text("Page colour"))
            Text("Colours the Quran page only. Brightness is in Reading.").font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
        }
    }

    private func card(_ value: PageShade, _ title: LocalizedStringKey) -> some View {
        OptionCard(selected: settings.pageShade == value, title: title, minHeight: 100, pick: { settings.pageShade = value }) {
            PagePreview(shade: value, height: 52).clipShape(RoundedRectangle(cornerRadius: 6)).padding(.bottom, 4)
        }
    }
}

/// The first two ayahs of page 1, drawn by the page renderer's paint rules (real mushaf glyphs) on the shade's background.
struct PagePreview: View {
    let shade: PageShade
    let height: CGFloat
    private static let lines = ["md-line-07", "md-line-08"]
    @State private var scene = PageScenes.cached(page: 1)

    var body: some View {
        Canvas { ctx, size in
            guard let scene else { return }
            PageRenderer.drawLines(ctx, scene: scene, lines: Self.lines, in: CGRect(origin: .zero, size: size).insetBy(dx: 8, dy: 6), shade: shade)
        }
        .frame(maxWidth: .infinity, minHeight: height, maxHeight: height)
        .background(shade.background)
        .environment(\.layoutDirection, .leftToRight)  // a picture of the page: nothing mirrors
        .task { if scene == nil { scene = await PageScenes.request(page: 1, priority: .userInitiated).value } }
    }
}
