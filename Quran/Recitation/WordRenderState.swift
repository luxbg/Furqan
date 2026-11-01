import Foundation

/// How a word's glyph is drawn. Raw values are what `setWordStates` in the page's JS reads.
nonisolated enum WordRenderState: Int {
    case visible = 0, masked = 1, red = 2, underlined = 3

    init(_ status: WordStatus) {
        switch status {
        case .shown, .correct: self = .visible
        case .hidden, .pending: self = .masked
        case .correctAfterMistake: self = .red
        case .mistakeLive, .mistakeCommitted: self = .underlined
        }
    }

    /// Which of two words sharing one glyph wins: it reveals once all are revealed, and is underlined if any is red.
    fileprivate var rank: Int {
        switch self {
        case .visible: return 0
        case .red: return 1
        case .masked: return 2
        case .underlined: return 3
        }
    }

    static func merged(_ a: WordRenderState, _ b: WordRenderState) -> WordRenderState { a.rank >= b.rank ? a : b }
}

/// Glyph id -> render state for one page's words. Ayah markers aren't word glyphs, so they stay visible.
nonisolated func wordRenderStates(page: Int, snapshot: TrackerSnapshot, database: QuranDatabase) -> [String: Int] {
    var states: [String: WordRenderState] = [:]
    for flat in database.flatIndicesByPage[page] ?? [] {
        let state = WordRenderState(snapshot.status(of: flat))
        for id in database.slot(atFlatIndex: flat).svgElementIds {
            states[id] = states[id].map { .merged($0, state) } ?? state
        }
    }
    return states.compactMapValues { $0 == .visible ? nil : $0.rawValue }
}
