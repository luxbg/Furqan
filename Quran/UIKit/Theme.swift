import SwiftUI

/// App palette and sizes from the design canvas ("all boards"). Every screen is built from these.
enum Theme {
    static let background = Color(hex: "242322")
    static let surface = Color(hex: "2c2b2a")
    static let raised = Color(hex: "3b3a38")
    static let line = Color(hex: "4a4845")
    static let gold = Color(hex: "c9a24a")
    static let goldHover = Color(hex: "d6b25c")
    static let goldPressed = Color(hex: "b08a36")
    static let good = Color(hex: "7fc08a")
    static let bad = Color(hex: "ef7b6f")
    static let link = Color(hex: "6ea8ff")
    static let text = Color(hex: "f2efe8")
    static let icon = Color(hex: "C7C2B8")
    static let textSecondary = Color(hex: "a8a399")
    static let textTertiary = Color(hex: "7d786f")
    /// A secondary button's outline: 3.6:1 on the page, over the 3:1 non-text minimum. `raised` is only 1.4:1.
    static let controlEdge = textTertiary

    static let cardRadius: CGFloat = 14
    static let floatingShadow = Color.black.opacity(0.45)
}
