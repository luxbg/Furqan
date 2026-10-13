import Foundation

/// Decides which words of a fresh (full re-decode, non-append-only)
/// hypothesis are trustworthy enough to act on: LocalAgreement-2 - a word
/// counts once two consecutive decodes agree on it (and on everything
/// before it), or immediately once trailing silence means the utterance's
/// final decode is stable.
enum HypothesisStabilizer {
    /// How many leading words of `current` to treat as stable.
    static func stableCount(current: [String], previous: [String], trailingSilence: Bool) -> Int {
        if trailingSilence { return current.count }
        var n = 0
        while n < current.count, n < previous.count, current[n] == previous[n] { n += 1 }
        return n
    }

    /// Whisper loops ("a b c a b c a b c ...") on noise - collapses any
    /// n-gram (n ≤ 3) repeated 3+ times consecutively to one copy. Returns
    /// the indices of `words` to keep.
    static func indicesAfterCollapsingLoops(_ words: [String]) -> [Int] {
        var keep = Array(words.indices)
        var changed = true
        while changed {
            changed = false
            let w = keep.map { words[$0] }
            outer: for n in 1...3 {
                guard w.count >= n * 3 else { continue }
                var i = 0
                while i + n * 3 <= w.count {
                    let gram = Array(w[i..<(i + n)])
                    var reps = 1
                    while i + (reps + 1) * n <= w.count, Array(w[(i + reps * n)..<(i + (reps + 1) * n)]) == gram { reps += 1 }
                    if reps >= 3 {
                        keep.removeSubrange((i + n)..<(i + reps * n))
                        changed = true
                        break outer
                    }
                    i += 1
                }
            }
        }
        return keep
    }
}
