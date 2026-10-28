import Foundation

/// The model's probabilities at a stopped word's final-harakah position: what it wrote, and each ending that is
/// acceptable at a stop (sukun, no harakah, the harakah as written).
struct WaqfEvidence: Equatable {
    var emitted: Float
    var sukun: Float
    var none: Float
    var written: Float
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

/// Adapts a front end that only reports its current words (`CausalStreamingASR.Update`: committed + preview, the
/// last few of which the decoder can still roll back) to `ASROutput`: words more than `volatileWords` from the end
/// are settled for good, or all of them once the reciter is silent.
struct RecitationWordStream {
    /// ~8 rolled-back tokens are about two words.
    var volatileWords = 2
    private(set) var settled: [ASRWord] = []

    mutating func update(words: [String], pauseAfter: Set<Int>, trailingSilence: Bool) -> ASROutput {
        let all = words.enumerated().map { ASRWord(text: $1, pauseAfter: pauseAfter.contains($0)) }
        let settleTo = trailingSilence ? all.count : max(0, all.count - volatileWords)
        if settleTo > settled.count { settled += all[settled.count..<settleTo] }
        return ASROutput(settled: settled, open: Array(all.dropFirst(settled.count)), trailingSilence: trailingSilence)
    }
}
