import SwiftUI

extension DigitStyle {
    /// `base` with the digits the user chose. Only Arabic has a choice; the other languages keep theirs.
    func locale(from base: Locale) -> Locale {
        guard self == .arabicIndic, base.language.languageCode?.identifier == "ar" else { return base }
        return Locale(identifier: "ar-u-nu-arab")
    }
}

/// The ring of the score: a quarter-turn from the top, in the reading direction (so it sweeps the other way in Arabic).
struct ScoreRing: View {
    var percent: Int
    @Environment(\.layoutDirection) private var direction
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            Circle().stroke(Theme.raised, lineWidth: 4)
            Circle()
                .trim(from: 0, to: CGFloat(min(100, max(0, percent))) / 100)
                .stroke(Theme.good, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .scaleEffect(x: direction == .rightToLeft ? -1 : 1)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.3), value: percent)
            Text((Double(percent) / 100).formatted(.percent.precision(.fractionLength(0))))
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(Theme.text)
                .minimumScaleFactor(0.8)
                .lineLimit(1)
        }
        .frame(width: 52, height: 52)
    }
}

/// The bar while a session records (variant C of #24): the score ring, the mistake count, the eye and Done.
/// No elapsed time is ever drawn. The eye only shows or hides the page; the score does not depend on it.
struct RecordingPill: View {
    var percent: Int
    var mistakes: Int
    var showsWholePage: Bool
    var onToggleEye: () -> Void
    var onDone: () -> Void
    /// Read here so a change in Settings reaches the pill; tests pass their own.
    var digitStyle: DigitStyle = AppSettings.shared.digitStyle

    @Environment(\.locale) private var locale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var flash = false

    var body: some View {
        HStack(spacing: 12) {
            score
            RoundIconButton(
                systemImage: showsWholePage ? "eye" : "eye.slash",
                label: showsWholePage ? "Hide what is ahead" : "Show whole page",
                style: .plain, isOn: showsWholePage, action: onToggleEye)
            GoldPillButton(label: "Done", action: onDone)
        }
        .padding(.horizontal, 12)
        .frame(height: 76)
        .background(Capsule().fill(Theme.surface.opacity(0.96)))
        .overlay(Capsule().strokeBorder(Theme.raised, lineWidth: 1))
        .shadow(color: Theme.floatingShadow, radius: 15, y: 10)
        .environment(\.locale, digitStyle.locale(from: locale))
        .onChange(of: mistakes) { old, new in
            guard new > old else { return }
            flash = true
            Task {
                try? await Task.sleep(for: .milliseconds(600))
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.4)) { flash = false }
            }
        }
    }

    /// One VoiceOver element: "Score, 96 percent, 2 mistakes". It updates often, so VoiceOver does not announce each change.
    private var score: some View {
        HStack(spacing: 12) {
            ScoreRing(percent: percent)
            VStack(alignment: .leading, spacing: 0) {
                Text("\(mistakes)")
                    .font(.system(size: 18, weight: .bold))
                    .foregroundStyle(mistakes > 0 ? Theme.bad : Theme.textSecondary)
                    .padding(.horizontal, 4)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Theme.bad.opacity(flash ? 0.22 : 0)))
                Text("Mistakes label \(mistakes)")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.textSecondary)
                    .padding(.horizontal, 4)
            }
            .fixedSize()
            .frame(minWidth: 52, alignment: .leading)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Score"))
        .accessibilityValue(Text("\(percent) percent, \(mistakes) mistakes"))
        .accessibilityAddTraits(.updatesFrequently)
    }
}
