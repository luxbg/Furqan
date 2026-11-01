import Foundation

/// `end` is nil while still silent (already >= minSilence).
nonisolated struct SilenceEvent: Equatable {
    var start: Sample
    var end: Sample?
}

nonisolated enum WordStatus: Equatable {
    case hidden, shown, pending, correct, correctAfterMistake, mistakeLive, mistakeCommitted
}

nonisolated enum TrackerPhase: Equatable {
    case locating, tracking, finished
}

nonisolated struct TrackerConfig: Equatable {
    var minSilenceMs = 100
    var stopTolMs = 150
    var floorPercentile = 10
    var floorWindowMs = 5_000
    var floorClampDb: Float = -75
    var enterDb: Float = 6
    var exitDb: Float = 9
    var dedupeTolMs = 120
    var lockMinWords = 3
    var minWordConfidence: Float = 0
    var whitelist: [LetterConfusion] = []
}

/// One reference word, with both Tanzil spellings.
nonisolated struct RefWord: Equatable {
    var plain: String
    var alt: String
    var ayahIndex: Int
}

/// The whole-Quran word stream the tracker reads. Shareable across trackers.
nonisolated final class TrackerReference {
    let words: [RefWord]

    init(words: [RefWord]) {
        self.words = words
    }

    convenience init(database: QuranDatabase) {
        self.init(words: database.flatWords.map { RefWord(plain: $0.rawWord, alt: $0.rawWordAlt, ayahIndex: $0.ayahIndex) })
    }
}

nonisolated struct Attempt: Equatable {
    var flat: Int
    var heard: String
    var start: Sample
    var end: Sample
}

/// The immutable layer. Two runs with the same final words have equal `CommittedState`s.
nonisolated struct CommittedState: Equatable {
    var bound = 0
    var cursor = 0
    var revealed: Set<Int> = []
    var mistakeWords: Set<Int> = []
    var attempts: [Attempt] = []
    var endSample: Sample = 0
}

nonisolated struct TrackerSnapshot: Equatable {
    var phase = TrackerPhase.locating
    /// Start of the ayah the session began from; nil while locating.
    var bound: Int?
    /// Next expected word, committed + tail; nil while locating.
    var cursor: Int?
    var committed = CommittedState()
    /// Non-default statuses by flat index; read through `status(of:)`.
    var statuses: [Int: WordStatus] = [:]

    /// Locating: `hidden`. Tracking: `shown` before the bound and for head words, `hidden` for untouched words.
    /// Finished: never `hidden` or a mistake status: untouched words are `shown`, red words are `correctAfterMistake`.
    func status(of flat: Int) -> WordStatus {
        statuses[flat] ?? .hidden
    }

    /// Clean revealed words / attempted words (revealed ∪ mistakes), committed layer. 0 when nothing was attempted.
    var accuracy: Double { 0 }
    var mistakeCount: Int { 0 }
}

/// Pure and deterministic: the same events always give the same snapshot.
nonisolated struct RecitationTracker {
    init(reference: TrackerReference, config: TrackerConfig = TrackerConfig()) {}

    mutating func asr(_ update: ASRUpdate) {}
    mutating func silence(_ event: SilenceEvent) {}
    mutating func clock(_ now: Sample) {}
    mutating func end() {}

    var snapshot: TrackerSnapshot { TrackerSnapshot() }
}
