import Foundation

/// What the popover for one red word says: the word as written, what the model heard, and why it counts as wrong.
nonisolated struct MistakeInfo: Equatable {
    enum Reason: Equatable {
        case wrongWord, skipped, vowelMarks
        /// A word read right: only from a tap on it, to see what the recognizer heard around it.
        case correct
        /// Shown by the hint key (#44). Only from a saved session: the live popover is for red words.
        case hinted
        /// String-catalog key of the title.
        var key: String {
            switch self {
            case .wrongWord: "Wrong word"
            case .skipped: "Skipped"
            case .vowelMarks: "Vowel marks"
            case .hinted: "Hint"
            case .correct: "Correct"
            }
        }
        /// For VoiceOver, which reads plain strings: in the app's language, not the system's.
        func title(in language: AppLanguage) -> String {
            String(localized: String.LocalizationValue(key), bundle: language.bundle, locale: language.locale)
        }
    }
    var flat: Int
    var expected: String
    /// Empty when nothing was heard for the word (skipped).
    var heard: String
    var reason: Reason
    /// The last few words the recognizer heard up to this one, in order (what was said, as opposed to what was written).
    var recent: [String] = []

    static let recentCount = 4
    /// The words heard up to the first one settled on `flat` or later (a skipped word is settled by the word that skipped it).
    static func recent(_ flat: Int, _ snapshot: TrackerSnapshot) -> [String] {
        let all = snapshot.heard
        guard let at = all.firstIndex(where: { $0.flat >= flat }) else { return all.suffix(recentCount).map(\.heard) }
        return all[max(0, at - recentCount + 1)...at].map(\.heard)
    }

    /// nil unless `flat` is a word drawn red or underlined: a mistake, committed or still live. Only reads the snapshot:
    /// the score and the tracker stay as they are.
    init?(flat: Int, snapshot: TrackerSnapshot, database: QuranDatabase) {
        guard Self.isRed(flat, snapshot), database.flatWords.indices.contains(flat) else { return nil }
        let word = database.flatWords[flat]
        self.flat = flat
        expected = word.rawWord
        // The word stays the expected one while later words are judged against it, each logging an attempt on it, so the
        // first attempt is what was heard for it. Attempts are in the order they were logged, and the live list already
        // holds the committed ones, so the first match is the earliest.
        let attempt = (snapshot.liveAttempts + snapshot.committed.attempts).first { $0.flat == flat }
        // Heard one of the next three words instead: this one was skipped, not misread. Not when it also reads as this word (a
        // repeated word such as دَكًّا دَكًّا): that is a vowel mistake.
        func reads(_ w: FlatWord) -> Bool? { attempt.map { ArabicMatch.sameLetters($0.heard, w.rawWord) || ArabicMatch.sameLetters($0.heard, w.rawWordAlt) } }
        let skippedOver = (1...3).contains { database.flatWords.indices.contains(flat + $0) && reads(database.flatWords[flat + $0]) == true } && reads(word) == false
        heard = skippedOver ? "" : attempt?.heard ?? ""
        if heard.isEmpty { reason = .skipped }
        else if reads(word) == true { reason = .vowelMarks }
        else { reason = .wrongWord }
        recent = Self.recent(flat, snapshot)
    }

    /// A word read right (a tap on it).
    init?(recited flat: Int, snapshot: TrackerSnapshot, database: QuranDatabase) {
        guard snapshot.status(of: flat) == .correct, database.flatWords.indices.contains(flat) else { return nil }
        self.flat = flat
        expected = database.flatWords[flat].rawWord
        heard = ""
        reason = .correct
        recent = Self.recent(flat, snapshot)
    }

    static func isRed(_ flat: Int, _ snapshot: TrackerSnapshot) -> Bool {
        switch snapshot.status(of: flat) {
        case .mistakeLive, .mistakeCommitted, .correctAfterMistake: true
        default: false
        }
    }

    /// The red word drawn with this glyph id on `page` (a joined waw shares its glyph with the next word: the red one wins).
    /// `anyWord`: a word read right counts too (a tap), not only a red one (VoiceOver and Tab stops).
    init?(svgID: String, page: Int, snapshot: TrackerSnapshot, database: QuranDatabase, anyWord: Bool = false) {
        let flats = (database.flatIndicesByPage[page] ?? []).filter { database.slot(atFlatIndex: $0).svgElementIds.contains(svgID) }
        if let flat = flats.first(where: { Self.isRed($0, snapshot) }) { self.init(flat: flat, snapshot: snapshot, database: database) }
        else if anyWord, let flat = flats.first { self.init(recited: flat, snapshot: snapshot, database: database) }
        else { return nil }
    }
}
