import SwiftUI

#if DEBUG
/// Every kit control in both directions. Launch with `-kitGallery YES` to open it instead of the reader.
struct KitGallery: View {
    var body: some View {
        HStack(spacing: 0) {
            pane(title: "English", rtl: false)
            Rectangle().fill(Theme.raised).frame(width: 1)
            pane(title: "العربية", rtl: true)
        }
        .background(Theme.background)
        .frame(minWidth: 860, minHeight: 600)
    }

    private func pane(title: String, rtl: Bool) -> some View {
        let language: AppLanguage = rtl ? .arabic : .english
        return Pane(title: title)
            .environment(\.layoutDirection, language.layoutDirection)
            .environment(\.locale, language.locale)
    }

    private struct Pane: View {
        let title: String
        @State private var mode = 1
        @State private var keepHidden = true
        @State private var recordings = false
        @State private var strictness = 1

        var body: some View {
            ScrollView {
                VStack(alignment: .leading, spacing: 26) {
                    Text(title).font(.system(size: 26, weight: .semibold)).foregroundStyle(Theme.text)

                    section("Round icon button" as LocalizedStringKey) {
                        HStack(spacing: 14) {
                            RoundIconButton(label: "History", glyph: { HistoryGlyph() }) {}
                            RoundIconButton(systemImage: "mic", label: "Start reciting", style: .primary) {}
                            RoundIconButton(systemImage: "gearshape", label: "Settings") {}
                            Spacer().frame(width: 4)
                            HStack(spacing: 10) {
                                Text("96%").font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.text)
                                RoundIconButton(systemImage: "eye.slash", label: "Show whole page", style: .plain) {}
                            }
                            .padding(.leading, 18).padding(.trailing, 6).frame(height: 64)
                            .background(Capsule().fill(Theme.surface))
                            .overlay(Capsule().strokeBorder(Theme.raised, lineWidth: 1))
                        }
                    }

                    section("Round icon button states: disabled, busy, focus ring, pressed look is on click" as LocalizedStringKey) {
                        HStack(spacing: 14) {
                            RoundIconButton(label: "History", glyph: { HistoryGlyph() }) {}.disabled(true)
                            RoundIconButton(systemImage: "mic", label: "Start reciting", style: .primary, isBusy: true) {}
                            RoundIconButton(systemImage: "gearshape", label: "Settings", showsFocusRing: true) {}
                            RoundIconButton(systemImage: "eye.slash", label: "Show whole page", style: .plain, showsFocusRing: true) {}
                        }
                        .padding(6)
                    }

                    section("Segmented control" as LocalizedStringKey) {
                        KitSegmentedControl(options: [(0, "Gentle"), (1, "Standard"), (2, "Strict")],
                                            selection: $mode)
                            .frame(maxWidth: 360)
                    }

                    section("Switch" as LocalizedStringKey) {
                        KitCard {
                            VStack(spacing: 0) {
                                KitRow(title: "Start with the page hidden ahead", subtitle: "The eye in the bar shows the whole page") {
                                    Toggle("Start with the page hidden ahead", isOn: $keepHidden).toggleStyle(KitSwitchStyle())
                                }
                                KitDivider()
                                KitRow(title: "Keep recordings of my sessions", subtitle: "Stored only on this Mac. Never uploaded") {
                                    Toggle("Keep recordings of my sessions", isOn: $recordings).toggleStyle(KitSwitchStyle())
                                }
                            }
                        }
                    }

                    section("Card" as LocalizedStringKey) {
                        HStack(spacing: 12) {
                            ForEach([(0, "Gentle" as LocalizedStringKey), (1, "Standard"), (2, "Strict")], id: \.0) { id, name in
                                Button { strictness = id } label: {
                                    KitCard(selected: strictness == id) {
                                        VStack(alignment: .leading, spacing: 6) {
                                            Text(name).font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.text)
                                            Text("Wrong or missing words count. Pauses and restarts are forgiven.").font(.system(size: 12.5)).foregroundStyle(Theme.textSecondary)
                                                .fixedSize(horizontal: false, vertical: true)
                                        }
                                        .padding(16)
                                    }
                                }
                                .buttonStyle(.plain)
                                .accessibilityAddTraits(strictness == id ? .isSelected : [])
                            }
                        }
                    }
                }
                .padding(28)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }

        private func section<C: View>(_ name: LocalizedStringKey, @ViewBuilder _ content: () -> C) -> some View {
            VStack(alignment: .leading, spacing: 10) {
                Text(name).font(.system(size: 13)).foregroundStyle(Theme.textSecondary)
                content()
            }
        }
    }
}
#endif
