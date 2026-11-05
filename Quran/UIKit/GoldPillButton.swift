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
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(label).font(.system(size: 14, weight: .bold)).lineLimit(1).fixedSize()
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
            @Environment(\.isFocused) private var isFocused
            @Environment(\.accessibilityReduceMotion) private var reduceMotion
            @State private var hovering = false

            private var pressed: Bool { configuration.isPressed || KitForcedState.value == "pressed" }
            private var isHovering: Bool { hovering || KitForcedState.value == "hover" }
            private var ringShown: Bool { isFocused || showsFocusRing || KitForcedState.value == "focus" }

            var body: some View {
                configuration.label
                    .foregroundStyle(Theme.background)
                    .padding(.horizontal, 20)
                    .frame(minWidth: 44, minHeight: 44)
                    .background(Capsule().fill(pressed ? Color(hex: "b08a36") : (isHovering ? Color(hex: "d6b25c") : Theme.gold)))
                    .overlay { if ringShown { Capsule().inset(by: -4).strokeBorder(Theme.gold, lineWidth: 2) } }
                    .scaleEffect(pressed && !reduceMotion ? 0.96 : 1)
                    .contentShape(Capsule())
                    .onHover { hovering = $0 }
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.1), value: pressed)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.1), value: hovering)
            }
        }
    }
}
