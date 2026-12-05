import SwiftUI

/// QURAN_FORCE_STATE=hover|pressed|focus: draw every kit button in that state, for review screenshots that cannot hold the pointer.
enum KitForcedState {
    #if DEBUG
    static let value = ProcessInfo.processInfo.environment["QURAN_FORCE_STATE"]
    #else
    static let value: String? = nil
    #endif
}

/// The one prominent text button of a view (Done in the recording pill): gold, 44 pt tall.
/// Rest, hover, pressed and keyboard-focus looks follow variant C of the #24 design.
struct GoldPillButton: View {
    let label: LocalizedStringKey
    var showsFocusRing = false
    var systemImage: String?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Group {
                if let systemImage { Label(label, systemImage: systemImage) }
                else { Text(label) }
            }
            .font(.system(size: 14, weight: .bold)).lineLimit(1).fixedSize()
        }
        .buttonStyle(Style(showsFocusRing: showsFocusRing))
        .focusEffectDisabled()  // the face draws the gold ring itself
    }

    private struct Style: ButtonStyle {
        let showsFocusRing: Bool

        func makeBody(configuration: Configuration) -> some View {
            Face(configuration: configuration, showsFocusRing: showsFocusRing)
        }

        private struct Face: View {
            let configuration: ButtonStyle.Configuration
            let showsFocusRing: Bool
            @Environment(\.isEnabled) private var isEnabled
            @Environment(\.isFocused) private var isFocused
            @Environment(\.accessibilityReduceMotion) private var reduceMotion
            @State private var hovering = false

            private var pressed: Bool { isEnabled && (configuration.isPressed || KitForcedState.value == "pressed") }
            private var isHovering: Bool { isEnabled && (hovering || KitForcedState.value == "hover") }
            private var ringShown: Bool { isFocused || showsFocusRing || KitForcedState.value == "focus" }

            var body: some View {
                configuration.label
                    .foregroundStyle(Theme.onGold)
                    .padding(.horizontal, 20)
                    .frame(minWidth: 44, minHeight: 44)
                    .background(Capsule().fill(pressed ? Theme.goldPressed : (isHovering ? Theme.goldHover : Theme.gold)))
                    .overlay { if ringShown { Capsule().inset(by: -4).strokeBorder(Theme.goldInk, lineWidth: 2) } }
                    .scaleEffect(pressed && !reduceMotion ? 0.96 : 1)
                    .opacity(isEnabled ? 1 : 0.5)
                    .contentShape(Capsule())
                    .onHover { hovering = $0 }
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.1), value: pressed)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.1), value: hovering)
            }
        }
    }
}
