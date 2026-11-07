import CoreGraphics
import SwiftUI

/// How the pages are laid out in the window. The page never depends on the bar: the recording bar floats over the pages at the
/// trailing edge, so idle, recording and hidden leave every page exactly where it is.
enum PageFit {
    /// Below this window width the app shows one page.
    static let singlePageMaxWidth: CGFloat = 900

    /// Space under the pages, so the page number at the foot of a page does not touch the window edge.
    static let bottomMargin: CGFloat = 4

    /// Gap between the two pages of a spread. The text of each page is pinned to the inner edge, so this is the visible gap
    /// between the frames; a window short of width gives it up first so the pages can grow.
    static func spreadSpacing(width: CGFloat) -> CGFloat { min(40, max(16, width * 0.025)) }

    /// Width the bar takes from the trailing edge (pill, its margin to the edge, a gap): the History/Session overlay keeps its content
    /// clear of it.
    static var barClearance: CGFloat { RecordingPill.width + RecitationControlBar.sideMargin + 8 }

    /// One page's cell: the whole window height less the bottom margin, and the window's width (one page) or half of it less half
    /// the spread spacing (two pages). `PageSpread` lays pages out in exactly these cells.
    static func cell(windowWidth: CGFloat, windowHeight: CGFloat) -> CGSize {
        let single = windowWidth < singlePageMaxWidth
        let spacing = single ? 0 : spreadSpacing(width: windowWidth)
        return CGSize(width: single ? windowWidth : (windowWidth - spacing) / 2, height: windowHeight - bottomMargin)
    }
}

/// The pages of a spread in the window: one page, or two side by side (`left` is the even page), each in its `PageFit.cell`. Takes
/// the whole window; nothing about the bar is an input, so the bar can never move a page.
struct PageSpread<Left: View, Right: View>: View {
    let singlePage: Bool
    let windowWidth: CGFloat
    @ViewBuilder var left: () -> Left
    @ViewBuilder var right: () -> Right

    var body: some View {
        Group {
            if singlePage {
                right()
            } else {
                HStack(spacing: PageFit.spreadSpacing(width: windowWidth)) {
                    left()
                    right()
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.bottom, PageFit.bottomMargin)
    }
}
