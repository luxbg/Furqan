import CoreGraphics

/// How the page leaves room for the bottom bar. The page fills the window height; the bar floats over its bottom edge.
enum PageFit {
    /// The bar as drawn: the recording pill and the padding under it.
    static let barHeight: CGFloat = RecordingPill.height + RecitationControlBar.bottomPadding
    /// Gap kept between the bar's top and the text above it.
    static let clearance: CGFloat = 6
    /// The page's header and footer rows (SVGPageView CSS): the footer sits under the frame, the header above it.
    static let footerRow: CGFloat = 12
    static let headerRow: CGFloat = 20
    /// How far the last line of text sits above the frame's bottom edge (the air inside the frame): a fixed part plus a
    /// share of the page's height, fitted to renders of page 415 at five window sizes (a little under what was measured).
    /// `testBarClearsTextAtSeveralWindowSizes` checks it against real renders.
    static let textAboveFrameFixed: CGFloat = 3
    static let textAboveFrame: CGFloat = 0.053

    /// Extra space under the page so the text ends above the bar. Solves `inset + footer + fixed + share * pageHeight >= bar + clearance`
    /// with `pageHeight = windowHeight - header - footer - inset`. Depends on the window only, never on whether the bar is
    /// showing, so tapping the page to hide the bar never resizes it.
    static func bottomInset(windowHeight: CGFloat) -> CGFloat {
        let pageHeight = max(0, windowHeight - headerRow - footerRow)
        return max(0, (barHeight + clearance - footerRow - textAboveFrameFixed - textAboveFrame * pageHeight) / (1 - textAboveFrame))
    }

    /// Gap between the two pages of a spread. The text of each page is pinned to the inner edge, so this is the visible gap
    /// between the frames; a window short of width gives it up first so the pages can grow.
    static func spreadSpacing(width: CGFloat) -> CGFloat { min(40, max(16, width * 0.025)) }
}
