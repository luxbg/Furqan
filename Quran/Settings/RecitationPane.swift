import SwiftUI

/// Recitation (#43): how a wrong word is handled. Standard marks it red and lets you carry on; Strict waits on it.
/// Read when a recitation starts, so a change applies to the next one.
struct RecitationPane: View {
    var settings = AppSettings.shared
    var mic = MicUse.shared
    var onTry: () -> Void = {}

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
            KitCard {
                KitRow(title: "Start with the page hidden", subtitle: "From your next recitation") {
                    Toggle("Start with the page hidden", isOn: Bindable(settings).startPageHidden).toggleStyle(KitSwitchStyle()).labelsHidden()
                }
            }
            MistakeSoundSection(settings: settings).padding(.top, 8)
            tryRow.padding(.top, 8)
        }
    }

    /// "Try it on a verse" (#45). Off while the reading window has the microphone.
    private var tryRow: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Try it on a verse").font(.system(size: 14)).foregroundStyle(Theme.text)
                Text(mic.readingBusy ? "Finish your recitation first" : "Read Al-Fatiha once to see how your settings feel")
                    .font(.system(size: 12)).foregroundStyle(Theme.textSecondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            GoldPillButton(label: "Start test", action: onTry)
                .disabled(mic.readingBusy || mic.testBusy).opacity(mic.readingBusy || mic.testBusy ? 0.4 : 1)
        }
        .padding(.horizontal, 18).padding(.vertical, 12)
        .overlay(RoundedRectangle(cornerRadius: Theme.cardRadius).strokeBorder(Theme.line, style: StrokeStyle(lineWidth: 1, dash: [4, 4])))
    }

    private func card(_ value: StrictnessLevel, _ title: LocalizedStringKey, _ subtitle: LocalizedStringKey) -> some View {
        OptionCard(selected: settings.strictness == value, title: title, subtitle: subtitle, minHeight: 92, pick: { settings.strictness = value }) { EmptyView() }
    }
}
