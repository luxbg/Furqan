import SwiftUI

/// The Settings window (#42, variant B): icon sidebar in groups, About at the bottom, the chosen pane on the right.
/// The sidebar takes the leading edge, so it sits on the right in Arabic.
struct SettingsView: View {
    @State private var pane = SettingsPane.general
    @FocusState private var sidebarFocused: Bool
    /// "Try it on a verse" (#45) while it replaces the Recitation pane.
    @State private var trying: TryVerse?

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Rectangle().fill(Theme.raised).frame(width: 1)
            detail
        }
        .frame(width: 780, height: 540)
        .background(Theme.background)
        .preferredColorScheme(.dark)
        .onAppear { sidebarFocused = true }
        .onChange(of: pane) { endTry() }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(SettingsPane.groups.indices, id: \.self) { g in
                ForEach(SettingsPane.groups[g]) { row($0) }
                Spacer().frame(height: 10)
            }
            Spacer(minLength: 0)
            row(.about)
        }
        .padding(10)
        .frame(width: 210)
        .background(Theme.surface)
        .focusable()
        .focused($sidebarFocused)
        .focusEffectDisabled()
        .onMoveCommand { dir in
            switch dir {
            case .up: pane = pane.moved(by: -1)
            case .down: pane = pane.moved(by: 1)
            default: break
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Settings"))
    }

    private func row(_ p: SettingsPane) -> some View {
        let selected = p == pane
        return Button { pane = p } label: {
            HStack(spacing: 10) {
                Image(systemName: p.symbol)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(selected ? Theme.background : Theme.text)
                    .frame(width: 24, height: 24)
                    .background(RoundedRectangle(cornerRadius: 6).fill(selected ? Theme.gold : Theme.raised))
                    .accessibilityHidden(true)
                Text(p.title).font(.system(size: 13.5, weight: selected ? .semibold : .regular)).foregroundStyle(Theme.text)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 8).fill(selected ? Theme.raised : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func startTry() {
        let test = TryVerse()
        if test.start() { trying = test }
    }

    private func endTry() {
        trying?.cancel()
        trying = nil
        sidebarFocused = true
    }

    @ViewBuilder private var detail: some View {
        if pane == .recitation, let trying {
            TryVerseView(test: trying, onBack: endTry).frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            scrolling
        }
    }

    private var scrolling: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                Text(pane.title).font(.system(size: 24, weight: .semibold)).foregroundStyle(Theme.text)
                    .accessibilityAddTraits(.isHeader)
                switch pane {
                case .general: GeneralPane()
                case .reading: ReadingPane()
                case .recitation: RecitationPane(onTry: startTry)
                case .history: HistoryDataPane()
                case .audio: AudioPane()
                case .about: AboutPane()
                default: PlaceholderPane()
                }
            }
            .padding(.horizontal, 40).padding(.vertical, 36)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

extension SettingsPane {
    var title: LocalizedStringKey {
        switch self {
        case .general: "General"
        case .reading: "Reading"
        case .recitation: "Recitation"
        case .audio: "Audio and model"
        case .appearance: "Appearance"
        case .history: "History and data"
        case .about: "About Furqan"
        }
    }
}

private struct PlaceholderPane: View {
    var body: some View {
        Text("This pane arrives in a later update.").font(.system(size: 13)).foregroundStyle(Theme.textSecondary)
    }
}

private struct AboutPane: View {
    @Environment(\.openWindow) private var openWindow
    private var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "" }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text("Version \(version)").font(.system(size: 13)).foregroundStyle(Theme.textSecondary)
            KitCard {
                KitRow(title: "Welcome tour", subtitle: "See the first-run introduction again") {
                    Button("Show again") { Onboarding.reopen(newWindow: { openWindow(id: QuranApp.mainWindowID); return true }) }
                        .buttonStyle(.bordered).controlSize(.large)
                }
            }
        }
    }
}
