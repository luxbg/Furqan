import Foundation

nonisolated enum CompareMode: Equatable {
    case connected, stop, provisionalEnd
}

nonisolated enum CompareResult: Equatable {
    case correct, pending, mistake
}

/// A pair of letters the model confuses and we forgive, in either direction.
nonisolated struct LetterConfusion: Hashable {
    let a: Character
    let b: Character
}

/// Tashkeel-aware comparison of a heard word with a reference word.
nonisolated enum ArabicMatch {
    /// Passes if `heard` passes against either `ref` or `alt`.
    static func compare(_ heard: String, ref: String, alt: String? = nil, mode: CompareMode,
                        whitelist: [LetterConfusion] = []) -> CompareResult {
        .mistake
    }

    /// `w` is a shorter letter-prefix of `ref`, all its marks match, and its last letter has `ref`'s mark, no mark, or sukun.
    static func isFragment(_ w: String, of ref: String, whitelist: [LetterConfusion] = []) -> Bool {
        false
    }

    /// Same letters after normalisation, marks ignored.
    static func sameLetters(_ a: String, _ b: String, whitelist: [LetterConfusion] = []) -> Bool {
        false
    }
}
