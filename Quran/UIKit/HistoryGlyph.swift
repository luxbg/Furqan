import SwiftUI

/// Counter-clockwise arrow around clock hands. In right-to-left the arrow turns the other way (it means "back in time", and
/// back follows reading order) but the hands stay: a clock reads the same in every language (HIG, Right to left > Interface icons).
/// `clock.arrow.circlepath` mirrors nothing, so this is drawn.
struct HistoryGlyph: View {
    @Environment(\.layoutDirection) private var layoutDirection

    var body: some View {
        let stroke = StrokeStyle(lineWidth: 1.9, lineCap: .round, lineJoin: .round)
        ZStack {
            Arrow().stroke(Theme.icon, style: stroke)
                .scaleEffect(x: layoutDirection == .rightToLeft ? -1 : 1)
            Hands().stroke(Theme.icon, style: stroke)
        }
        // Left unpinned the strokes came out mirrored in right-to-left (seen in screenshots), hands included;
        // pinned here, only the arrow is flipped, by hand, above.
        .environment(\.layoutDirection, .leftToRight)
        .frame(width: 24, height: 24)
        .scaleEffect(0.92)
    }

    /// Lucide "history" on a 24 pt grid: the open ring and its arrow head.
    private struct Arrow: Shape {
        func path(in rect: CGRect) -> Path {
            let k = rect.width / 24
            func pt(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: rect.minX + x * k, y: rect.minY + y * k) }
            var p = Path()
            // From the left, down through the bottom and right, to the top: three quarters of the ring, counter-clockwise on screen.
            p.addArc(center: pt(12, 12), radius: 9 * k, startAngle: .degrees(180), endAngle: .degrees(-90), clockwise: true)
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
