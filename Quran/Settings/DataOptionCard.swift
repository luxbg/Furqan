import SwiftUI

/// A choice drawn as a card with a gold border and tick when picked (History and data retention, Reading layout). One of a group.
struct OptionCard<Face: View>: View {
    let selected: Bool
    let title: LocalizedStringKey
    var subtitle: LocalizedStringKey? = nil
    var minHeight: CGFloat = 58
    let pick: () -> Void
    @ViewBuilder var face: Face

    var body: some View {
        Button(action: pick) {
            KitCard(selected: selected) {
                VStack(alignment: .leading, spacing: 4) {
                    face.accessibilityHidden(true)
                    Text(title).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Theme.text)
                    if let subtitle { Text(subtitle).font(.system(size: 12)).foregroundStyle(Theme.textSecondary).fixedSize(horizontal: false, vertical: true) }
                }
                .padding(.horizontal, 14).padding(.vertical, 12)
                .frame(maxWidth: .infinity, minHeight: minHeight, alignment: .topLeading)
                .overlay(alignment: .topTrailing) {
                    if selected { Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.goldInk).padding(10).accessibilityHidden(true) }
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(true, interactions: .activate)  // Tab reaches it without the system's full keyboard access
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
