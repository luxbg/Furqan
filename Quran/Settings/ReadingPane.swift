import SwiftUI

/// Reading (#48, variant B): page layout as cards with a little drawing each, follow my recitation, brightness with a swatch that dims.
/// All three write straight to `AppSettings`; the reading page listens (`ContentView`).
struct ReadingPane: View {
    var settings = AppSettings.shared
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            if !PhoneLayout.isPhone {  // a phone is always one page
            VStack(alignment: .leading, spacing: 8) {
                Text("Page layout").font(.system(size: 12.5)).foregroundStyle(Theme.textSecondary).accessibilityHidden(true)
                HStack(alignment: .top, spacing: 10) {
                    layout(.auto, "Automatic", "Two pages when the window is wide")
                    layout(.onePage, "One page", "Always a single page")
                    layout(.facing, "Facing pages", "Like an open mushaf")
                }
                .accessibilityElement(children: .contain)
                .accessibilityLabel(Text("Page layout"))
                Text("Quran pages always read right to left.").font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
            }
            }
            KitCard {
                KitRow(title: "Follow my recitation", subtitle: "The page turns to keep your place") {
                    Toggle("Follow my recitation", isOn: Bindable(settings).followCursor).toggleStyle(KitSwitchStyle()).labelsHidden()
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("Brightness").font(.system(size: 12.5)).foregroundStyle(Theme.textSecondary).accessibilityHidden(true)
                KitCard { brightness }
            }
        }
    }

    private func layout(_ value: PageLayout, _ title: LocalizedStringKey, _ subtitle: LocalizedStringKey) -> some View {
        OptionCard(selected: settings.pageLayout == value, title: title, subtitle: subtitle, minHeight: 118, pick: { settings.pageLayout = value }) {
            LayoutDrawing(layout: value).frame(height: 52).padding(.bottom, 6)
        }
    }

    private var brightness: some View {
        HStack(spacing: 14) {
            // "قل" as the mushaf draws it (112:1, page 604), on the page colour in use.
            PagePreview(shade: settings.pageShade(dark: colorScheme == .dark), height: 44, page: 604, groups: ["md-word-003"])
                .frame(width: 44)
                .overlay(PageDimmer(brightness: settings.brightness))
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.line))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6) {
                Text(onThisDevice("Dims the page only, not your Mac’s screen", "Dims the page only, not your iPhone’s screen")).font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                HStack(spacing: 8) {
                    Image(systemName: "sun.min").foregroundStyle(Theme.textSecondary).accessibilityHidden(true)
                    Slider(value: Binding(get: { PageBrightness.effective(settings.brightness) }, set: { settings.brightness = $0 }), in: Self.brightnessRange) { Text("Brightness") }.labelsHidden().tint(Theme.goldInk)
                    Image(systemName: "sun.max").foregroundStyle(Theme.textSecondary).accessibilityHidden(true)
                    Text(PageBrightness.effective(settings.brightness), format: .percent.precision(.fractionLength(0)))
                        .font(.system(size: 12.5).monospacedDigit()).foregroundStyle(Theme.textSecondary).frame(minWidth: 40, alignment: .trailing)
                        .accessibilityHidden(true)
                }
            }
        }
        .padding(.horizontal, 18).padding(.vertical, 14)
        .accessibilityElement(children: .contain)
    }

    /// A page dimmed to nothing is unreadable, so the slider stops at 10%.
    static let brightnessRange = PageBrightness.minimum...1.0
}

/// The layout's picture: the open book, as one or two page rectangles (Automatic shows the second as a dashed outline).
/// Drawn left to right on purpose: it is a picture of pages, not text, and mirrors nothing.
private struct LayoutDrawing: View {
    let layout: PageLayout

    var body: some View {
        HStack(spacing: 4) {
            if layout != .onePage { page(dashed: layout == .auto) }
            page(dashed: false)
        }
        .frame(maxWidth: .infinity)
        .environment(\.layoutDirection, .leftToRight)
    }

    private func page(dashed: Bool) -> some View {
        RoundedRectangle(cornerRadius: 2)
            .fill(dashed ? Color.clear : Theme.raised)
            .overlay(RoundedRectangle(cornerRadius: 2).strokeBorder(Theme.textSecondary, style: StrokeStyle(lineWidth: 1.5, dash: dashed ? [3, 3] : [])))
            .frame(width: 26, height: 44)
    }
}
