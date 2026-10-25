import Foundation

/// Decides which halts count as real mistakes.
///
/// The ASR sometimes flags a word wrong for a decode or two and then takes
/// it back (a hallucinated mistake). A flag is therefore only a candidate:
/// it must be present on `confirmTicks` consecutive decodes before it is
/// counted. A candidate that vanishes first is dropped. Once confirmed a
/// mistake is permanent for the session - reciting the word correctly
/// afterwards does not un-count it.
nonisolated struct MistakeLedger: Equatable {
    /// Consecutive decodes a flag must survive to count.
    static let confirmTicks = 3

    /// Flat word indices of counted mistakes.
    private(set) var confirmed: Set<Int> = []
    /// Mistakes the reciter overruled ("not a mistake"): never counted again this session.
    private var dismissed: Set<Int> = []
    /// Flat index -> consecutive decodes it has been flagged.
    private var streaks: [Int: Int] = [:]

    var count: Int { confirmed.count }

    /// Feeds one decode's flags (`flagged` = flat indices judged wrong this
    /// decode, incl. a still-standing halt). Returns newly counted indices.
    @discardableResult
    mutating func tick(flagged: Set<Int>) -> [Int] {
        var next: [Int: Int] = [:]
        var newlyConfirmed: [Int] = []
        for index in flagged where !confirmed.contains(index) && !dismissed.contains(index) {
            let streak = (streaks[index] ?? 0) + 1
            if streak >= Self.confirmTicks {
                confirmed.insert(index)
                newlyConfirmed.append(index)
            } else {
                next[index] = streak
            }
        }
        streaks = next
        return newlyConfirmed.sorted()
    }

    /// Counts mistakes at once (non-strict mode: the frontier has already moved on, so there is no standing flag).
    mutating func confirm(_ indices: [Int]) { confirmed.formUnion(indices.filter { !dismissed.contains($0) }) }

    /// The reciter says this word was fine (e.g. the ASR misheard): uncount it for good.
    mutating func dismiss(_ index: Int) {
        confirmed.remove(index)
        streaks[index] = nil
        dismissed.insert(index)
    }

    /// Drops pending candidates (not counted ones), e.g. after a replay of
    /// buffered history whose mistakes are not news.
    mutating func clearCandidates() { streaks = [:] }

    /// Accuracy % from recited words: (attempted - wrong) / attempted, 100 when nothing attempted.
    static func accuracy(attempted: Int, wrong: Int) -> Int {
        guard attempted > 0 else { return 100 }
        let right = max(0, attempted - wrong)
        return Int((Double(right) / Double(attempted) * 100).rounded())
    }
}
