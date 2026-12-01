import Foundation

/// How a word's glyph is drawn. Raw values are what `setWordStates` in the page's JS reads.
nonisolated enum WordRenderState: Int {
    case visible = 0, masked = 1, red = 2, underlined = 3, current = 5
    /// A masked word drawn dimmed because the eye shows the whole page. Only ever the output of `showAll`; the tracker never sets it.
    case ahead = 6
    /// A red word the reader marked correct (#66): drawn green, not counted. Only ever set from the saved session, never by the tracker.
    case fixed = 7
    /// Standard's wrong word: its text drawn red at once, no underline (the owner's call; VoiceOver announces the mistake). Ranks and
    /// counts as a mistake like `underlined`, so it wins a shared glyph and stays tappable.
    case redUnderlined = 8
    /// A word shown by the hint key (#44): plum, counted as a mistake. `hintBlurred` is its first step, drawn at a light blur.
    case hinted = 4, hintBlurred = 9

    init(_ status: WordStatus) {
        switch status {
        case .shown, .correct: self = .visible
        case .hidden, .pending: self = .masked
        case .correctAfterMistake: self = .red
        case .mistakeLive, .mistakeCommitted: self = .underlined
        case .hinted: self = .hinted
        }
    }

    /// Which of two words sharing one glyph wins: it reveals once all are revealed, and is underlined if any is red.
    fileprivate var rank: Int {
        switch self {
        case .visible: return 0
        case .current: return 1
        case .ahead: return 3  // a masked word shown dimmed: ranks as masked. Never merged anyway: `showAll` maps after merging.
        case .red: return 2
        case .fixed: return 1
        case .masked: return 3
        case .hinted, .hintBlurred: return 4  // a hint shows a shared glyph at once; a live mistake's underline still wins
        case .underlined, .redUnderlined: return 5
        }
    }

    static func merged(_ a: WordRenderState, _ b: WordRenderState) -> WordRenderState { a.rank >= b.rank ? a : b }
}

/// Glyph id -> render state for one page's words and their stop marks. Ayah markers, juz stars and sajda marks stay
/// visible. `showAll` (the eye) draws masked words dimmed instead of hidden, and a live mistake as a red word instead of a hidden one with an
/// underline; it changes nothing else, and never the tracker. `blurredHint`: the word at the hint's first step, blurred until the next press.
nonisolated func wordRenderStates(page: Int, snapshot: TrackerSnapshot, database: QuranDatabase, showAll: Bool = false, markedCorrect: Set<Int> = [],
                                  blurredHint: Int? = nil) -> [String: Int] {
    var states: [String: WordRenderState] = [:]
    for flat in database.flatIndicesByPage[page] ?? [] {
        var state = flat == snapshot.currentWord ? WordRenderState.current : WordRenderState(snapshot.status(of: flat))
        // Standard shows the wrong word, red, the moment it is judged; Strict keeps it hidden under an underline.
        if snapshot.strictness == .standard, state == .underlined { state = .redUnderlined }
        if markedCorrect.contains(flat), state == .underlined || state == .red || state == .redUnderlined { state = .fixed }
        if flat == blurredHint { state = .hintBlurred }  // before the tracker's snapshot even has the hint
        for id in database.slot(atFlatIndex: flat).svgElementIds {
            states[id] = states[id].map { .merged($0, state) } ?? state
        }
        // A stop mark follows its word, but only the word itself gets the underline.
        let mark: WordRenderState = state == .underlined ? .masked : state == .redUnderlined ? .red : state
        for id in database.slot(atFlatIndex: flat).waqfSvgElementIds {
            states[id] = states[id].map { .merged($0, mark) } ?? mark
        }
    }
    return states.compactMapValues { state in
        guard state != .visible else { return nil }
        guard showAll else { return state.rawValue }
        switch state {
        case .masked: return WordRenderState.ahead.rawValue
        case .underlined: return WordRenderState.red.rawValue
        default: return state.rawValue
        }
    }
}
