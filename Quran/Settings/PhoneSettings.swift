#if os(iOS)
import SwiftUI

/// Settings on the iPhone (#61): a full-screen page, not a sheet. A list of the panes; each opens full screen with the Mac pane view
/// unchanged, and Done closes it all.
struct PhoneSettings: View {
    var done: () -> Void
    @State private var trying: TryVerse?

    var body: some View {
        NavigationStack {
            List {
                ForEach(SettingsPane.groups.indices, id: \.self) { g in
                    Section { ForEach(SettingsPane.groups[g]) { row($0) } }
                }
                Section { row(.about) }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.background)
            .navigationTitle(Text("Settings"))
            .navigationBarTitleDisplayMode(.large)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done", action: done).foregroundStyle(Theme.goldInk) } }
            .navigationDestination(for: SettingsPane.self) { detail($0) }
        }
        .tint(Theme.goldInk)
    }

    private func row(_ p: SettingsPane) -> some View {
        NavigationLink(value: p) {
            HStack(spacing: 12) {
                Image(systemName: p.symbol).font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.goldInk)
                    .frame(width: 32, height: 32).background(RoundedRectangle(cornerRadius: 9).fill(Theme.raised)).accessibilityHidden(true)
                Text(p.title).foregroundStyle(Theme.text)
            }
        }
        .listRowBackground(Theme.surface)
    }

    @ViewBuilder private func detail(_ pane: SettingsPane) -> some View {
        Group {
            if pane == .recitation, let trying {
                TryVerseView(test: trying, onBack: { trying.cancel(); self.trying = nil })
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 24) {
                        switch pane {
                        case .general: GeneralPane()
                        case .reading: ReadingPane()
                        case .recitation: RecitationPane(onTry: { let t = TryVerse(); if t.start() { trying = t } })
                        case .history: HistoryDataPane()
                        case .audio: AudioPane()
                        case .appearance: AppearancePane()
                        case .about: AboutPane()
                        }
                    }
                    .padding(.horizontal, 16).padding(.vertical, 12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .background(Theme.background)
        .navigationTitle(Text(pane.title))
        .navigationBarTitleDisplayMode(.inline)
    }
}
#endif
