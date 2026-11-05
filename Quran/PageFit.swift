import CoreGraphics

/// How the page leaves room for the bottom bar. The page fills the window height; the bar floats over its bottom edge.
enum PageFit {
    /// The recording pill as drawn: 64 pt tall plus its 28 pt bottom padding.
    static let barHeight: CGFloat = 92
    /// From the window's bottom edge up to the last line of text with no inset: the footer row, the frame's bottom border
    /// and the air inside the frame. Measured on a typical window (spread, 1512 x 912).
    static let textToWindowBottom: CGFloat = 68
    /// Gap kept between the bar's top and the text above it.
    static let clearance: CGFloat = 6

    /// Extra space under the page so the text ends above the bar. A constant, so showing or hiding the bar never resizes the page.
    static let bottomInset: CGFloat = max(0, barHeight + clearance - textToWindowBottom)

    /// Gap between the two pages of a spread. The text of each page is pinned to the inner edge, so this is the visible gap
    /// between the frames; a window short of width gives it up first so the pages can grow.
    static func spreadSpacing(width: CGFloat) -> CGFloat { min(40, max(16, width * 0.025)) }
}
