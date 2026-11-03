import SwiftUI

/// The round buttons of the bar: History, mic, Settings. `label` is the VoiceOver name and the tooltip.
struct RoundIconButton: View {
    enum Style {
        case secondary  // 52 pt, surface with outline
        case primary    // 68 pt, gold
        case plain      // 44 pt, no background (eye inside the pill)

        var size: CGFloat { self == .primary ? 68 : self == .secondary ? 52 : 44 }
    }

    let systemImage: String
    let label: LocalizedStringKey
    var style: Style = .secondary
    var isOn: Bool? = nil
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: style == .primary ? 24 : 19, weight: style == .primary ? .semibold : .regular))
                .foregroundStyle(style == .primary ? Theme.background : Theme.icon)
                .frame(width: style.size, height: style.size)
                .background(background)
                .overlay { if style == .secondary { Circle().strokeBorder(Theme.raised, lineWidth: 1) } }
                .shadow(color: style == .plain ? .clear : Theme.floatingShadow, radius: style == .primary ? 15 : 12, y: 8)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(Text(label))
        .accessibilityLabel(Text(label))
        .accessibilityAddTraits(isOn == true ? .isSelected : [])
    }

    @ViewBuilder private var background: some View {
        switch style {
        case .primary: Circle().fill(Theme.gold).brightness(hovering ? 0.06 : 0)
        case .secondary: Circle().fill(Theme.surface.opacity(0.96)).brightness(hovering ? 0.04 : 0)
        case .plain: Circle().fill(Theme.raised.opacity(hovering ? 0.6 : 0))
        }
    }
}
