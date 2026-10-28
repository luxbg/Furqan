import Foundation

/// Session mistake arithmetic. Which words count is `TrackState`'s job: a mistake is only judged on settled
/// (never-changing) ASR words, and once counted it stays counted unless the reciter dismisses it.
nonisolated enum MistakeLedger {
    /// Accuracy % from recited words: (attempted - wrong) / attempted, 100 when nothing attempted.
    static func accuracy(attempted: Int, wrong: Int) -> Int {
        guard attempted > 0 else { return 100 }
        let right = max(0, attempted - wrong)
        return Int((Double(right) / Double(attempted) * 100).rounded())
    }
}
