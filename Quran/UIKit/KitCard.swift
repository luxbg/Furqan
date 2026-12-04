import SwiftUI

/// Surface card with a hairline border; `selected` turns the border gold (strictness cards).
struct KitCard<Content: View>: View {
    var selected = false
    @ViewBuilder var content: Content

    var body: some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: Theme.cardRadius).fill(Theme.surface))
            .overlay(RoundedRectangle(cornerRadius: Theme.cardRadius).strokeBorder(selected ? Theme.goldInk : Theme.raised, lineWidth: 1))
    }
}

/// A settings row inside a card: title, optional subtitle, trailing control. Stack rows with `KitDivider`.
struct KitRow<Trailing: View>: View {
    let title: LocalizedStringKey
    var subtitle: LocalizedStringKey? = nil
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 14)).foregroundStyle(Theme.text)
                if let subtitle { Text(subtitle).font(.system(size: 12)).foregroundStyle(Theme.textSecondary) }
            }
            Spacer(minLength: 0)
            trailing
        }
        .padding(.horizontal, 18)
        .frame(minHeight: 56)
    }
}

struct KitDivider: View {
    var body: some View { Rectangle().fill(Theme.raised).frame(height: 1) }
}
