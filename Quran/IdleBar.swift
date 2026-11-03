import SwiftUI

/// The resting bar: History, the mic, Settings in one centred row. Follows the layout direction, so in Arabic History sits on the right.
struct IdleBar: View {
    /// Between tapping start (or Done) and the pipeline being ready: the mic shows a spinner, the rest waits.
    var isPreparing: Bool
    var onHistory: () -> Void
    var onStart: () -> Void
    var onSettings: () -> Void

    var body: some View {
        HStack(spacing: 14) {
            RoundIconButton(label: "History", help: "Show history (\u{2318}Y)", glyph: AnyView(HistoryGlyph()), action: onHistory)
                .disabled(isPreparing)
            RoundIconButton(systemImage: "mic", label: "Start reciting", style: .primary, isBusy: isPreparing, action: onStart)
            RoundIconButton(systemImage: "gearshape", label: "Settings", help: "Open settings (\u{2318},)", action: onSettings)
                .disabled(isPreparing)
        }
    }
}

/// Counter-clockwise arrow around clock hands. In right-to-left the arrow turns the other way (it means "back in time", and
/// back follows reading order) but the hands stay: a clock reads the same in every language (HIG, Right to left › Interface icons).
/// `clock.arrow.circlepath` cannot do that, it mirrors nothing.
private struct HistoryGlyph: View {
    @Environment(\.layoutDirection) private var layoutDirection

    var body: some View {
        let stroke = StrokeStyle(lineWidth: 1.9, lineCap: .round, lineJoin: .round)
        ZStack {
            ArrowArc().stroke(Theme.icon, style: stroke)
                .scaleEffect(x: layoutDirection == .rightToLeft ? -1 : 1)
            Hands().stroke(Theme.icon, style: stroke)
        }
        .environment(\.layoutDirection, .leftToRight)  // shapes mirror themselves in right-to-left; only the arrow should, by hand above
        .frame(width: 24, height: 24)
        .scaleEffect(0.92)
    }

    /// Lucide "history" on a 24 pt grid: the open ring, its arrow head.
    private struct ArrowArc: Shape {
        func path(in rect: CGRect) -> Path {
            let k = rect.width / 24
            func pt(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: rect.minX + x * k, y: rect.minY + y * k) }
            var p = Path()
            p.move(to: pt(3, 12))
            // 270 degrees from the left, down through the bottom and right, to the top.
            for i in 1...90 {
                let a = Double.pi - Double(i) / 90 * 1.5 * Double.pi
                p.addLine(to: pt(12 + 9 * cos(a), 12 + 9 * sin(a)))
            }
            p.addQuadCurve(to: pt(5.26, 5.74), control: pt(8.2, 3.5))
            p.addLine(to: pt(3, 8))
            p.move(to: pt(3, 3)); p.addLine(to: pt(3, 8)); p.addLine(to: pt(8, 8))
            return p
        }
    }

    private struct Hands: Shape {
        func path(in rect: CGRect) -> Path {
            let k = rect.width / 24
            var p = Path()
            p.move(to: CGPoint(x: rect.minX + 12 * k, y: rect.minY + 7 * k))
            p.addLine(to: CGPoint(x: rect.minX + 12 * k, y: rect.minY + 12 * k))
            p.addLine(to: CGPoint(x: rect.minX + 16 * k, y: rect.minY + 14 * k))
            return p
        }
    }
}
