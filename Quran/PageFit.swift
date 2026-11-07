import CoreGraphics
import SwiftUI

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

    /// Below this window width the app shows one page (ContentView), and the bar stays at the bottom.
    static let singlePageMaxWidth: CGFloat = 900

    // MARK: Side bar
    // The upright bar floats in the empty margin beside the spread, so the pages stay exactly where they are. It is used when
    // that margin (window edge to the outer frame edge, in the layout with the full height) is wide enough for it; otherwise the
    // bottom bar and its inset stay as they were. Only the window size decides, so hiding the bar or starting a session never
    // moves a page. There is no dead band: crossing the line re-lays the pages out once; a window held on the line stays put.

    /// Gap kept below the page when the bar is on the side: the page number at the foot of the page does not touch the window edge.
    static let sideBottomInset: CGFloat = 4
    /// The page's geometry in its own units (pages 415 and 416, `SideBarRenderTests` checks them against real renders): the crop box
    /// of the art, the frame inside it, and the rows above and below it in points.
    static let cropWidth: CGFloat = 299.2, cropHeight: CGFloat = 467.4
    static let frameWidth: CGFloat = 293.2, frameInset: CGFloat = 3
    static let rowChrome: CGFloat = headerRow + footerRow + 4
    /// How far the hizb marker reaches past the frame, in page units: the 2-unit gap plus the 37-unit-wide marker, the same on all 239
    /// pages that have one (scanned on every page; a little over). It scales with the page, so at 1512x912 it is about 73 pt.
    static let markerReachUnits: CGFloat = 39.1
    static let barGap: CGFloat = 8
    /// Below this window height the side bar is not offered (the upright pill needs room above and below).
    static let minSideBarHeight: CGFloat = 480
    /// The bar's own width: pill, its distance to the window edge, and the gap to what is beside it.
    static var sideBarWidth: CGFloat { RecordingPill.uprightWidth + RecitationControlBar.sideMargin + barGap }

    /// Page scale (points per page unit) in the layout with the full window height.
    static func pageScale(width: CGFloat, height: CGFloat) -> CGFloat {
        let spacing = spreadSpacing(width: width)
        return max(0, min((height - sideBottomInset - rowChrome) / cropHeight, (width - spacing) / 2 / cropWidth))
    }

    /// What the upright bar needs between the page frame and the window edge: the hizb marker (it scales with the page), then the bar.
    static func sideBarNeed(width: CGFloat, height: CGFloat) -> CGFloat {
        sideBarWidth + markerReachUnits * pageScale(width: width, height: height)
    }

    /// Empty space between the window edge and the outer frame edge of the spread, laid out with the full window height.
    static func sideMargin(width: CGFloat, height: CGFloat) -> CGFloat {
        width / 2 - spreadSpacing(width: width) / 2 - (frameInset + frameWidth) * pageScale(width: width, height: height)
    }

    /// Which bar the window gets. Two pages only (a single page keeps the bottom bar), and never in a window too short for the pill.
    static func usesSideBar(width: CGFloat, height: CGFloat) -> Bool {
        width >= singlePageMaxWidth && height >= minSideBarHeight && sideMargin(width: width, height: height) >= sideBarNeed(width: width, height: height)
    }

    /// Space under the pages: a few points with the side bar (the page uses the height), else `bottomBarInset`.
    static func bottomInset(windowWidth: CGFloat, windowHeight: CGFloat) -> CGFloat {
        usesSideBar(width: windowWidth, height: windowHeight) ? sideBottomInset : bottomBarInset(windowHeight: windowHeight)
    }

    /// Extra space under the page so the text ends above the bottom bar. Solves `inset + footer + fixed + share * pageHeight >= bar + clearance`
    /// with `pageHeight = windowHeight - header - footer - inset`. Depends on the window only, never on whether the bar is
    /// showing, so tapping the page to hide the bar never resizes it.
    static func bottomBarInset(windowHeight: CGFloat) -> CGFloat {
        let pageHeight = max(0, windowHeight - headerRow - footerRow)
        return max(0, (barHeight + clearance - footerRow - textAboveFrameFixed - textAboveFrame * pageHeight) / (1 - textAboveFrame))
    }

    /// Gap between the two pages of a spread. The text of each page is pinned to the inner edge, so this is the visible gap
    /// between the frames; a window short of width gives it up first so the pages can grow.
    static func spreadSpacing(width: CGFloat) -> CGFloat { min(40, max(16, width * 0.025)) }
}
