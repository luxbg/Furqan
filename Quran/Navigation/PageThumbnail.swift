import SwiftUI

/// A rubʿ start: a full disc where a ḥizb begins, else a pie of the quarters passed. Clockwise from twelve in both languages.
struct RubPie: View {
    let quarter: Int
    var ink: Color = Theme.text

    var body: some View {
        Canvas { context, size in
            let rect = CGRect(origin: .zero, size: size)
            context.fill(Path(ellipseIn: rect), with: .color(quarter == 0 ? ink : ink.opacity(0.28)))
            guard quarter > 0 else { return }
            let centre = CGPoint(x: rect.midX, y: rect.midY)
            var slice = Path()
            slice.move(to: centre)
            slice.addArc(center: centre, radius: size.width / 2, startAngle: .degrees(-90), endAngle: .degrees(-90 + 90 * Double(quarter)), clockwise: false)
            slice.closeSubpath()
            context.fill(slice, with: .color(ink))
        }
        .environment(\.layoutDirection, .leftToRight)
        .accessibilityHidden(true)
    }
}

/// A page in miniature: three quiet lines standing for text, a solid line where a surah starts and a disc where a rubʿ starts,
/// each at its real height on the page. Marks sit on the right, where an Arabic line begins.
struct PageThumbnail: View {
    let marks: [PageIndex.Mark]
    /// The current page carries its number over its foot, so its marks are drawn in the height above it.
    var number: String?

    static let size = CGSize(width: 32, height: 44)
    static let tabHeight: CGFloat = 14
    private static let top: CGFloat = 7
    private static let disc: CGFloat = 8

    static func y(line: Int, current: Bool) -> CGFloat {
        let bottom = size.height - (current ? tabHeight + 5 : top)
        return top + CGFloat(line - 1) / CGFloat(PageIndex.linesPerPage - 1) * (bottom - top)
    }

    var body: some View {
        let current = number != nil
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 6).fill(Theme.raised)
            ForEach(filler(current: current), id: \.self) { y in
                bar(from: 6, to: Self.size.width - 6, y: y, height: 2.5, ink: Theme.textTertiary.opacity(0.7))
            }
            ForEach(marks.indices, id: \.self) { i in
                let mark = marks[i]
                let y = Self.y(line: mark.line, current: current)
                let end = Self.size.width - (mark.rub == nil ? 5 : 5 + Self.disc + 2.5)
                if mark.surah != nil {
                    bar(from: 5, to: end, y: y, height: 3.5, ink: Theme.text)
                } else {
                    bar(from: 6, to: end, y: y, height: 2.5, ink: Theme.textTertiary.opacity(0.7))
                }
                if let rub = mark.rub {
                    RubPie(quarter: rub.quarter).frame(width: Self.disc, height: Self.disc)
                        .offset(x: Self.size.width - 4 - Self.disc, y: y - Self.disc / 2)
                }
            }
            if let number {
                Text(verbatim: number)
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(Theme.onGold)
                    .minimumScaleFactor(0.8)
                    .frame(width: Self.size.width, height: Self.tabHeight)
                    .background(UnevenRoundedRectangle(bottomLeadingRadius: 6, bottomTrailingRadius: 6).fill(Theme.gold))
                    .offset(y: Self.size.height - Self.tabHeight)
            }
        }
        .frame(width: Self.size.width, height: Self.size.height, alignment: .topLeading)
        .overlay { if current { RoundedRectangle(cornerRadius: 8).inset(by: -2).strokeBorder(Theme.goldInk, lineWidth: 2) } }
        .environment(\.layoutDirection, .leftToRight)
        .accessibilityHidden(true)
    }

    /// The text lines that no mark takes the place of.
    private func filler(current: Bool) -> [CGFloat] {
        let ys: [CGFloat] = current ? [8, 15, 22] : [12, 22, 32]
        let taken = marks.map { Self.y(line: $0.line, current: current) }
        return ys.filter { y in !taken.contains { abs($0 - y) < 6 } }
    }

    private func bar(from: CGFloat, to: CGFloat, y: CGFloat, height: CGFloat, ink: Color) -> some View {
        Capsule().fill(ink).frame(width: max(0, to - from), height: height).offset(x: from, y: y - height / 2)
    }
}
