import Foundation

/// Finds silences in raw audio by energy. Feed consecutive chunks; each returned event upserts by `start`.
nonisolated struct SilenceDetector {
    private static let frame = 400   // 25 ms
    private static let hop = 160     // 10 ms

    private let config: TrackerConfig
    private var pending: [Float] = []
    private var pendingStart: Sample = 0
    private var history: [Float] = []
    private var silenceStart: Sample?
    private var emitted = false

    init(config: TrackerConfig = TrackerConfig()) {
        self.config = config
    }

    /// `samples` are 16 kHz mono; `start` is the absolute sample index of `samples[0]`.
    mutating func process(_ samples: [Float], start: Sample) -> [SilenceEvent] {
        if pendingStart + pending.count != start {
            pending = []
            pendingStart = start
        }
        pending += samples
        var events: [SilenceEvent] = []
        var offset = 0
        while pending.count - offset >= Self.frame {
            var power: Float = 0
            for x in pending[offset..<offset + Self.frame] { power += x * x }
            let db = 10 * log10(max(power / Float(Self.frame), 1e-12))
            if let event = advance(db: db, frameStart: pendingStart + offset) { events.append(event) }
            offset += Self.hop
        }
        pending.removeFirst(offset)
        pendingStart += offset
        return events
    }

    private mutating func advance(db: Float, frameStart: Sample) -> SilenceEvent? {
        let frameEnd = frameStart + Self.frame
        history.append(db)
        if history.count > config.floorWindowMs / 10 { history.removeFirst() }
        let sorted = history.sorted()
        let floor = max(sorted[(sorted.count - 1) * config.floorPercentile / 100], config.floorClampDb)
        let minSamples = config.minSilenceMs * 16

        guard let start = silenceStart else {
            if db < floor + config.enterDb {
                silenceStart = frameStart
                emitted = false
            }
            return nil
        }
        if db > floor + config.exitDb {
            // The first loud frame ends just past the speech onset, the best estimate of where the gap ended.
            let long = frameEnd - start >= minSamples
            silenceStart = nil
            return emitted || long ? SilenceEvent(start: start, end: frameEnd) : nil
        }
        if !emitted, frameEnd - start >= minSamples {
            emitted = true
            return SilenceEvent(start: start, end: nil)
        }
        return nil
    }
}
