import Foundation

/// What the page drawing and the pages around it share.
enum MushafPage {
    /// The red of a mistake word and its underline.
    static let mistakeRedHex = "#E5534B"

    /// Where the Quranic text sits horizontally inside the page's frame. Facing pages pin their text to the inner edge so the gap
    /// between the two blocks of text stays fixed however wide the window is.
    enum TextAlign: String {
        case center = "xMidYMid", leading = "xMinYMid", trailing = "xMaxYMid"
    }
}
