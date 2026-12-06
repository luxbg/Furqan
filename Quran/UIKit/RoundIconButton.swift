import SwiftUI

enum RoundIconKind {
    case secondary  // 52 pt, surface with outline
    case primary    // 68 pt, gold
    case plain      // 44 pt, no background (eye inside the pill)

    /// The phone's capsule (#61) is slimmer: 44 pt round buttons, 48 pt for the mic.
    var size: CGFloat { PhoneLayout.isPhone ? (self == .primary ? 48 : 44) : self == .primary ? 68 : self == .secondary ? 52 : 44 }
}

/// The round buttons of the bar: History, mic, Settings. `label` is the VoiceOver name and the tooltip.
/// Rest, hover, pressed, disabled, busy and keyboard-focus looks follow board A of the design.
struct RoundIconButton<Glyph: View>: View {
    let label: LocalizedStringKey
    var style: RoundIconKind = .secondary
    var isOn: Bool? = nil
    /// Tooltip when it says more than the name, e.g. "Show history (⌘Y)"; VoiceOver keeps `label`.
    var help: LocalizedStringKey? = nil
    /// A spinner in place of the icon, and no clicks: the action is under way. VoiceOver says "Loading".
    var isBusy = false
    /// Draws the focus ring without keyboard focus (kit gallery, tests).
    var showsFocusRing = false
    let glyph: Glyph
    let action: () -> Void

    init(label: LocalizedStringKey, style: RoundIconKind = .secondary, isOn: Bool? = nil, help: LocalizedStringKey? = nil,
         isBusy: Bool = false, showsFocusRing: Bool = false, @ViewBuilder glyph: () -> Glyph, action: @escaping () -> Void) {
        self.label = label; self.style = style; self.isOn = isOn; self.help = help
        self.isBusy = isBusy; self.showsFocusRing = showsFocusRing; self.glyph = glyph(); self.action = action
    }

    var body: some View {
        Button(action: action) {
            if isBusy {
                BusySpinner(color: style == .primary ? Theme.onGold : Theme.icon)
            } else {
                glyph
                    .font(.system(size: style == .primary ? 24 : 19, weight: style == .primary ? .semibold : .regular))
                    .foregroundStyle(style == .primary ? Theme.onGold : Theme.icon)
            }
        }
        .buttonStyle(RoundButtonStyle(kind: style, isOn: isOn == true, isBusy: isBusy, showsFocusRing: showsFocusRing))
        .focusEffectDisabled()  // the face draws the gold ring itself
        .disabled(isBusy)
        .help(Text(help ?? label))
        .accessibilityLabel(Text(label))
        .accessibilityValue(isBusy ? Text("Loading") : Text(verbatim: ""))
        .accessibilityAddTraits(isOn == true ? .isSelected : [])
    }
}

extension RoundIconButton where Glyph == Image {
    init(systemImage: String, label: LocalizedStringKey, style: RoundIconKind = .secondary, isOn: Bool? = nil,
         help: LocalizedStringKey? = nil, isBusy: Bool = false, showsFocusRing: Bool = false, action: @escaping () -> Void) {
        self.init(label: label, style: style, isOn: isOn, help: help, isBusy: isBusy, showsFocusRing: showsFocusRing,
                  glyph: { Image(systemName: systemImage) }, action: action)
    }
}

private struct RoundButtonStyle: ButtonStyle {
    let kind: RoundIconKind
    let isOn: Bool
    let isBusy: Bool
    let showsFocusRing: Bool

    func makeBody(configuration: Configuration) -> some View {
        Face(configuration: configuration, kind: kind, isOn: isOn, isBusy: isBusy, showsFocusRing: showsFocusRing)
    }

    /// A view of its own so it can read the environment (enabled, focused, Reduce Motion).
    private struct Face: View {
        let configuration: ButtonStyle.Configuration
        let kind: RoundIconKind
        let isOn: Bool
        let isBusy: Bool
        let showsFocusRing: Bool

        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.isFocused) private var isFocused
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @State private var hovering = false

        private var pressed: Bool { configuration.isPressed || KitForcedState.value == "pressed" }
        private var isHovering: Bool { hovering || KitForcedState.value == "hover" }
        private var ringShown: Bool { isFocused || showsFocusRing || KitForcedState.value == "focus" }

        var body: some View {
            configuration.label
                .frame(width: kind.size, height: kind.size)
                .background(background)
                .overlay { if kind == .secondary { Circle().strokeBorder(isHovering ? Theme.textSecondary : Theme.controlEdge, lineWidth: 1) } }
                .overlay { if ringShown { Circle().inset(by: -4).strokeBorder(Theme.goldInk, lineWidth: 2) } }
                .shadow(color: kind == .plain ? .clear : Theme.floatingShadow, radius: pressed ? 5 : (kind == .primary ? 15 : 12), y: pressed ? 3 : 8)
                .scaleEffect(pressed && !reduceMotion ? 0.94 : 1)
                .opacity(isEnabled || isBusy ? 1 : 0.4)
                .contentShape(Circle())
                .onHover { hovering = $0 }
                .animation(reduceMotion ? nil : .easeOut(duration: 0.1), value: pressed)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.1), value: hovering)
        }

        @ViewBuilder private var background: some View {
            switch kind {
            case .primary: Circle().fill(Theme.gold).brightness(pressed ? -0.1 : (isHovering ? 0.06 : 0))
            case .secondary: Circle().fill(pressed ? Theme.background : (isHovering ? Theme.raised : Theme.surface.opacity(0.96)))
            // An on toggle (the eye) keeps a fill, so its state is not carried by the icon shape alone.
            case .plain: Circle().fill(pressed ? (isOn ? Theme.background : Theme.raised) : (isOn ? Theme.raised : Theme.raised.opacity(isHovering ? 0.6 : 0)))
            }
        }
    }
}

/// A spinner whose ink we choose: `ProgressView` ignores `tint` on macOS, and its grey is about 2:1 on the gold mic.
private struct BusySpinner: View {
    let color: Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var turning = false

    var body: some View {
        Circle().trim(from: 0, to: 0.75)
            .stroke(color, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
            .frame(width: 22, height: 22)
            .rotationEffect(.degrees(turning ? 360 : 0))
            .animation(reduceMotion ? nil : .linear(duration: 0.9).repeatForever(autoreverses: false), value: turning)
            .onAppear { turning = true }
    }
}
