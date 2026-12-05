import SwiftUI

extension DigitStyle {
    /// `base` with the digits the user chose. Only Arabic has a choice; the other languages keep theirs.
    func locale(from base: Locale) -> Locale {
        guard self == .arabicIndic, base.language.languageCode?.identifier == "ar" else { return base }
        return Locale(identifier: "ar@numbers=arab")
    }
}

/// The score as a full circle whose colour moves from green to red as the score drops. Colour is never the only cue:
/// the percent is written inside and the mistake count sits beside it.
struct ScoreCircle: View {
    var percent: Int
    @Environment(\.locale) private var locale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// 100% and above is green (#7fc08a), 80% and below is red (#ef7b6f), linear in between (90% is the midpoint).
    static let greenAt = 100, redAt = 80

    /// 0 at `greenAt`, 1 at `redAt`, clamped.
    static func badness(percent: Int) -> Double {
        min(1, max(0, Double(greenAt - percent) / Double(greenAt - redAt)))
    }

    /// sRGB components 0...255 of the circle's colour.
    static func rgb(percent: Int) -> (r: Double, g: Double, b: Double) {
        let t = badness(percent: percent)
        func mix(_ a: Double, _ b: Double) -> Double { a + (b - a) * t }
        return (mix(127, 239), mix(192, 123), mix(138, 111))
    }

    static func color(percent: Int) -> Color {
        let t = badness(percent: percent), c = rgb(percent: percent)
        func hex(_ r: Double, _ g: Double, _ b: Double) -> String { String(format: "%02x%02x%02x", Int(r.rounded()), Int(g.rounded()), Int(b.rounded())) }
        // Light: `Theme.good` or `Theme.bad` of a light window, no slide: between the two it reads brown (#169).
        return Theme.dynamic(t < 0.5 ? "1e6b3a" : "a51d17", hex(c.r, c.g, c.b))
    }

    var body: some View {
        ZStack {
            Circle().stroke(Self.color(percent: percent), lineWidth: 4)
            Text((Double(percent) / 100).formatted(.percent.precision(.fractionLength(0)).locale(locale)))
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(Theme.text)
                .minimumScaleFactor(0.8)
                .lineLimit(1)
        }
        .frame(width: 52, height: 52)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.3), value: percent)
    }
}

/// The bar while a session records, standing upright at the window's side: the score circle, the mistake count, the eye and Done.
/// No elapsed time is ever drawn. The eye only shows or hides the page; the score does not depend on it.
struct RecordingPill: View {
    var percent: Int
    var mistakes: Int
    var showsWholePage: Bool
    /// The reciter went quiet with the page hidden: the eye pulses (a still ring with Reduce Motion) and VoiceOver hears why.
    var nudgesEye = false
    var onToggleEye: () -> Void
    var onDone: () -> Void
    /// Width of the pill: the widest part (the mistakes label, about 64 pt with its padding) plus the pill's own
    /// 12 pt padding each side plus a little slack (`BarLayoutTests` measures every language).
    static let width: CGFloat = 92
    /// The one gap between every pair of neighbouring parts (score circle, mistake count, eye, Done), and the padding above the
    /// first and below the last.
    static let gap: CGFloat = 12

    /// Read here so a change in Settings reaches the pill; tests pass their own.
    var digitStyle: DigitStyle = AppSettings.shared.digitStyle

    @Environment(\.locale) private var locale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var flash = false
    @State private var flashTask: Task<Void, Never>?

    var body: some View {
        VStack(spacing: Self.gap) {
            score
            RoundIconButton(
                systemImage: showsWholePage ? "eye" : "eye.slash",
                label: showsWholePage ? "Hide what is ahead" : "Show whole page",
                style: .plain, isOn: showsWholePage, action: onToggleEye)
                .overlay { if nudgesEye { EyePulse() } }
                .accessibilityHint(nudgesEye ? Text("Stuck? Tap the eye") : Text(verbatim: ""))
                .alignmentGuide(.eyeCentre) { $0[VerticalAlignment.center] }
            DoneCircleButton(action: onDone)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, Self.gap)
        .frame(width: Self.width)
        .background(Capsule().fill(Theme.surface.opacity(0.96)).shadow(color: Theme.floatingShadow, radius: 15, y: 10))
        .overlay(Capsule().strokeBorder(Theme.raised, lineWidth: 1))
        .environment(\.locale, digitStyle.locale(from: locale))
        .onDisappear { flashTask?.cancel() }
        .onChange(of: mistakes) { old, new in
            guard new > old else { return }
            flash = true
            flashTask?.cancel()  // a second mistake restarts the flash instead of the first one clearing it early
            flashTask = Task {
                try? await Task.sleep(for: .milliseconds(600))
                guard !Task.isCancelled else { return }
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.4)) { flash = false }
            }
        }
    }

    /// One VoiceOver element: "Score, 96 percent, 2 mistakes". It updates often, so VoiceOver does not announce each change.
    private var score: some View {
        VStack(spacing: Self.gap) {
            ScoreCircle(percent: percent)
            MistakeCount(mistakes: mistakes, flash: flash)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Score"))
        .accessibilityValue(Text("\(percent) percent, \(mistakes) mistakes"))
        .accessibilityAddTraits(.updatesFrequently)
    }
}

/// A gold ring around the eye that breathes; still under Reduce Motion.
private struct EyePulse: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var big = false

    var body: some View {
        Circle().strokeBorder(Theme.goldInk, lineWidth: 2)
            .scaleEffect(big && !reduceMotion ? 1.18 : 1)
            .opacity(big && !reduceMotion ? 0.35 : 1)
            .allowsHitTesting(false)
            .onAppear { withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) { big = true } }
    }
}

extension VerticalAlignment {
    private struct EyeCentre: AlignmentID {
        static func defaultValue(in d: ViewDimensions) -> CGFloat { d[VerticalAlignment.center] }
    }
    /// The vertical centre of the eye button; views without an eye centre on themselves.
    static let eyeCentre = VerticalAlignment(EyeCentre.self)
}

/// The mistake count with its label under it, one part of the pill.
struct MistakeCount: View {
    var mistakes: Int
    var flash = false

    var body: some View {
        VStack(spacing: 0) {
            Text("\(mistakes)")
                .font(.system(size: 18, weight: .bold))
                .foregroundStyle(mistakes > 0 ? Theme.bad : Theme.textSecondary)
                .padding(.horizontal, 4)
                .background(RoundedRectangle(cornerRadius: 6).fill(Theme.bad.opacity(flash ? 0.22 : 0)))
            Text("Mistakes label \(mistakes)")
                .font(.system(size: 13))
                .foregroundStyle(Theme.textSecondary)
                .padding(.horizontal, 4)
        }
        .fixedSize()
    }
}

/// Done in the upright pill: a gold circle with a check mark, the same size family as the round kit buttons, and the word under it.
/// VoiceOver reads "Done" once (the visible word is hidden from it).
struct DoneCircleButton: View {
    var showsFocusRing = false
    let action: () -> Void
    static let diameter: CGFloat = 52

    var body: some View {
        Button(action: action) { EmptyView() }
            .buttonStyle(Style(showsFocusRing: showsFocusRing))
            .focusEffectDisabled()  // the face draws the gold ring itself
            .accessibilityLabel(Text("Done"))
            .help(Text("Done"))
    }

    private struct Style: ButtonStyle {
        let showsFocusRing: Bool
        func makeBody(configuration: Configuration) -> some View { Face(configuration: configuration, showsFocusRing: showsFocusRing) }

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
                VStack(spacing: 2) {
                    Circle().fill(pressed ? Theme.goldPressed : (isHovering ? Theme.goldHover : Theme.gold))
                        .frame(width: DoneCircleButton.diameter, height: DoneCircleButton.diameter)
                        .overlay(Image(systemName: "checkmark").font(.system(size: 20, weight: .bold)).foregroundStyle(Theme.onGold))
                        .overlay { if ringShown { Circle().inset(by: -4).strokeBorder(Theme.goldInk, lineWidth: 2) } }
                        .scaleEffect(pressed && !reduceMotion ? 0.96 : 1)
                    Text("Done").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.textSecondary)
                        .lineLimit(1).fixedSize().accessibilityHidden(true)
                }
                .contentShape(Rectangle())
                .onHover { hovering = $0 }
                .animation(reduceMotion ? nil : .easeOut(duration: 0.1), value: pressed)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.1), value: hovering)
            }
        }
    }
}
