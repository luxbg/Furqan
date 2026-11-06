import Foundation

/// What the popover for one red word says: the word as written, what the model heard, and why it counts as wrong.
nonisolated struct MistakeInfo: Equatable {
    enum Reason: Equatable {
        case wrongWord, skipped, vowelMarks
        /// String-catalog key of the title.
        var key: String {
            switch self {
            case .wrongWord: "Wrong word"
            case .skipped: "Skipped"
            case .vowelMarks: "Vowel marks"
            }
        }
        /// For VoiceOver, which reads plain strings: in the app's language, not the system's.
        func title(in language: AppLanguage) -> String {
            String(localized: String.LocalizationValue(key), bundle: language.bundle, locale: language.locale)
        }
    }
    var flat: Int
    var expected: String
    /// Empty when nothing was heard for the word (skipped, or revealed with the button).
    var heard: String
    var reason: Reason

    /// nil unless `flat` is a word drawn red or underlined: a mistake, committed or still live. Only reads the snapshot:
    /// the score and the tracker stay as they are.
    init?(flat: Int, snapshot: TrackerSnapshot, database: QuranDatabase) {
        guard Self.isRed(flat, snapshot), database.flatWords.indices.contains(flat) else { return nil }
        let word = database.flatWords[flat]
        self.flat = flat
        expected = word.rawWord
        // The word stays the expected one while later words are judged against it, each logging an attempt on it: the
        // first is what was heard for this word. On a tie the live one (listed first), the newer revision, wins.
        let attempt = (snapshot.liveAttempts + snapshot.committed.attempts).filter { $0.flat == flat }.min { $0.start < $1.start }
        heard = attempt?.heard ?? ""
        // The tracker never turns a word with no Arabic letters red, so a mistake with nothing heard was passed over.
        if heard.isEmpty { reason = .skipped }
        else if ArabicMatch.sameLetters(heard, word.rawWord) || ArabicMatch.sameLetters(heard, word.rawWordAlt) { reason = .vowelMarks }
        else { reason = .wrongWord }
    }

    static func isRed(_ flat: Int, _ snapshot: TrackerSnapshot) -> Bool {
        switch snapshot.status(of: flat) {
        case .mistakeLive, .mistakeCommitted, .correctAfterMistake: true
        default: false
        }
    }

    /// The red word drawn with this glyph id on `page` (a joined waw shares its glyph with the next word: the red one wins).
    init?(svgID: String, page: Int, snapshot: TrackerSnapshot, database: QuranDatabase) {
        let flats = (database.flatIndicesByPage[page] ?? []).filter { database.slot(atFlatIndex: $0).svgElementIds.contains(svgID) }
        guard let flat = flats.first(where: { Self.isRed($0, snapshot) }) else { return nil }
        self.init(flat: flat, snapshot: snapshot, database: database)
    }
}
