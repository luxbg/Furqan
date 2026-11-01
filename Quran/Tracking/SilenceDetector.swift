import Foundation

/// Finds silences in raw audio by energy. Feed consecutive chunks; each returned event upserts by `start`.
nonisolated struct SilenceDetector {
    init(config: TrackerConfig = TrackerConfig()) {}

    /// `samples` are 16 kHz mono; `start` is the absolute sample index of `samples[0]`.
    mutating func process(_ samples: [Float], start: Sample) -> [SilenceEvent] {
        []
    }
}
