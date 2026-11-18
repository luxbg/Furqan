import SwiftUI

/// Recitation (#43): how a wrong word is handled. Standard marks it red and lets you carry on; Strict waits on it.
/// Read when a recitation starts, so a change applies to the next one.
struct RecitationPane: View {
    var settings = AppSettings.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Strictness").font(.system(size: 12.5)).foregroundStyle(Theme.textSecondary).accessibilityHidden(true)
            HStack(alignment: .top, spacing: 10) {
                card(.standard, "Standard", "A wrong word turns red and you carry on")
                card(.strict, "Strict", "Waits on a wrong word until you say it right")
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(Text("Strictness"))
            Text("Applies from your next recitation.").font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
        }
    }

    private func card(_ value: StrictnessLevel, _ title: LocalizedStringKey, _ subtitle: LocalizedStringKey) -> some View {
        OptionCard(selected: settings.strictness == value, title: title, subtitle: subtitle, minHeight: 92, pick: { settings.strictness = value }) { EmptyView() }
    }
}
