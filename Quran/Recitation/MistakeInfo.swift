import Foundation

/// What the popover for one red word says: the word as written, what the model heard, and why it counts as wrong.
nonisolated struct MistakeInfo: Equatable {
    enum Reason: Equatable { case wrongWord, skipped, vowelMarks }
    var flat: Int
    var expected: String
    /// Empty when nothing was heard for the word (skipped, or revealed with the button).
    var heard: String
    var reason: Reason

    /// nil unless `flat` is a counted mistake. Only reads the snapshot: the score and the tracker stay as they are.
    init?(flat: Int, snapshot: TrackerSnapshot, database: QuranDatabase) {
        guard snapshot.committed.mistakeWords.contains(flat), database.flatWords.indices.contains(flat) else { return nil }
        let word = database.flatWords[flat]
        self.flat = flat
        expected = word.rawWord
        let attempt = snapshot.committed.attempts.last { $0.flat == flat }
        heard = attempt?.heard ?? ""
        if heard.isEmpty { reason = .skipped }
        else if ArabicMatch.sameLetters(heard, word.rawWord) || ArabicMatch.sameLetters(heard, word.rawWordAlt) { reason = .vowelMarks }
        else { reason = .wrongWord }
    }

    /// The counted mistake drawn with this glyph id on `page` (a joined waw shares its glyph with the next word: the red one wins).
    init?(svgID: String, page: Int, snapshot: TrackerSnapshot, database: QuranDatabase) {
        let flats = (database.flatIndicesByPage[page] ?? []).filter { database.slot(atFlatIndex: $0).svgElementIds.contains(svgID) }
        guard let flat = flats.first(where: snapshot.committed.mistakeWords.contains) else { return nil }
        self.init(flat: flat, snapshot: snapshot, database: database)
    }
}
