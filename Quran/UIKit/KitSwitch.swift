import SwiftUI

/// Gold on / raised off, 44x26. Use as `Toggle(...).toggleStyle(KitSwitchStyle())`; the knob mirrors in right-to-left.
struct KitSwitchStyle: ToggleStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
                Capsule()
                    .fill(configuration.isOn ? Theme.goldInk : Theme.raised)
                    .frame(width: 44, height: 26)
                    .overlay(alignment: configuration.isOn ? .trailing : .leading) {
                        Circle()
                            .fill(configuration.isOn ? Theme.background : Theme.textSecondary)
                            .frame(width: 20, height: 20)
                            .padding(3)
                    }
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: configuration.isOn)
                    .contentShape(Capsule())
            }
        .buttonStyle(.plain)
        .accessibilityRepresentation { Toggle(isOn: configuration.$isOn) { configuration.label } }
    }
}
