import Foundation

/// How sure the model is of a stopped-on word's final mark: the word rescored with each possible ending (no mark,
/// a harakah, sukun, a tanween), as probabilities across those endings, and the one it wrote. The tracker reads off
/// the endings that are acceptable at a stop (sukun, none, the written harakah).
struct WaqfEvidence: Equatable, Codable {
    /// Unicode scalar of the written final mark; 0 = none.
    var emitted: UInt32
    var endings: [UInt32: Float]

    /// None, fatha, damma, kasra, sukun, fathatan, dammatan, kasratan.
    static let marks: [UInt32] = [0, 0x064E, 0x064F, 0x0650, 0x0652, 0x064B, 0x064C, 0x064D]

    func probability(_ mark: UInt32) -> Float { endings[mark] ?? 0 }
}

/// One word from the ASR front end.
struct ASRWord: Equatable {
    var text: String
    /// The reciter stopped after this word.
    var pauseAfter = false
    /// Only for a word with `pauseAfter`; nil = no evidence (accepted).
    var waqf: WaqfEvidence?
}

/// What the tracker reads from the ASR each poll.
struct ASROutput: Equatable {
    /// Append-only: a settled word never changes or disappears.
    var settled: [ASRWord]
    /// The words after `settled`; may change on every poll.
    var open: [ASRWord]
    var trailingSilence: Bool
}

/// Adapts a front end's current words (`CausalStreamingASR.Update`: committed + preview) to `ASROutput`. A front end
/// that knows which words are final says so (`Update.settled`, the rolling window); otherwise words more than
/// `volatileWords` from the end are settled for good (the decoder rolls back ~8 tokens), or all of them once the
/// reciter is silent. Settled words are kept as first seen: append-only even if the front end later rewrites them.
struct RecitationWordStream {
    /// ~8 rolled-back tokens are about two words.
    var volatileWords = 2
    private(set) var settled: [ASRWord] = []

    /// `settled`: how many words the front end itself knows are final (nil = guess: all but `volatileWords`).
    mutating func update(
        words: [String], pauseAfter: Set<Int>, waqf: [Int: WaqfEvidence] = [:], settled known: Int? = nil, trailingSilence: Bool
    ) -> ASROutput {
        let all = words.enumerated().map { ASRWord(text: $1, pauseAfter: pauseAfter.contains($0), waqf: waqf[$0]) }
        let settleTo = min(all.count, known ?? (trailingSilence ? all.count : max(0, all.count - volatileWords)))
        if settleTo > settled.count { settled += all[settled.count..<settleTo] }
        return ASROutput(settled: settled, open: Array(all.dropFirst(settled.count)), trailingSilence: trailingSilence)
    }
}
