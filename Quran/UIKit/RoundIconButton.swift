import SwiftUI

/// The round buttons of the bar: History, mic, Settings. `label` is the VoiceOver name and the tooltip.
struct RoundIconButton: View {
    enum Style {
        case secondary  // 52 pt, surface with outline
        case primary    // 68 pt, gold
        case plain      // 44 pt, no background (eye inside the pill)

        var size: CGFloat { self == .primary ? 68 : self == .secondary ? 52 : 44 }
    }

    var systemImage: String? = nil
    let label: LocalizedStringKey
    var style: Style = .secondary
    var isOn: Bool? = nil
    /// Tooltip when it says more than the name, e.g. "Show history (⌘Y)"; VoiceOver keeps `label`.
    var help: LocalizedStringKey? = nil
    /// A spinner in place of the icon, and no clicks: the action is under way.
    var isBusy = false
    /// Drawn instead of `systemImage` when the SF Symbol cannot do what the design needs.
    var glyph: AnyView? = nil
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            icon
                .frame(width: style.size, height: style.size)
                .background(background)
                .overlay { if style == .secondary { Circle().strokeBorder(Theme.raised, lineWidth: 1) } }
                .shadow(color: style == .plain ? .clear : Theme.floatingShadow, radius: style == .primary ? 15 : 12, y: 8)
                .contentShape(Circle())
        }
        .buttonStyle(PressScaleStyle())
        .disabled(isBusy)
        .onHover { hovering = $0 }
        .help(Text(help ?? label))
        .accessibilityLabel(Text(label))
        .accessibilityAddTraits(isOn == true ? .isSelected : [])
    }

    @ViewBuilder private var icon: some View {
        if isBusy {
            ProgressView().controlSize(.small).tint(style == .primary ? Theme.background : Theme.icon)
        } else if let glyph {
            glyph
        } else if let systemImage {
            Image(systemName: systemImage)
                .font(.system(size: style == .primary ? 24 : 19, weight: style == .primary ? .semibold : .regular))
                .foregroundStyle(style == .primary ? Theme.background : Theme.icon)
        }
    }

    @ViewBuilder private var background: some View {
        switch style {
        case .primary: Circle().fill(Theme.gold).brightness(hovering ? 0.06 : 0)
        case .secondary: Circle().fill(Theme.surface.opacity(0.96)).brightness(hovering ? 0.04 : 0)
        case .plain: Circle().fill(Theme.raised.opacity(hovering ? 0.6 : 0))
        }
    }
}

/// The press state a custom button needs: it shrinks a little while held.
private struct PressScaleStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.94 : 1)
            .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
    }
}
