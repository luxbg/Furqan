import Foundation

nonisolated enum MicVerdict: Equatable { case listening, noSignal, tooQuiet, good, tooLoud }

/// What the Audio pane's meter shows, from the last few seconds of 16 kHz samples, one block per tick (about 100 ms).
nonisolated struct MicLevel {
    // shortcut: thresholds are estimates (dBFS), tune them on real microphones.
    static let silenceDB: Float = -80, quietDB: Float = -40, loudDB: Float = -9
    static let clip: Float = 0.99
    /// Blocks remembered (about 3 s), and how many are needed before judging.
    static let window = 30, settle = 10

    private var blocks: [(db: Float, peak: Float)] = []

    mutating func add(_ samples: some Collection<Float>) {
        var sum: Float = 0, peak: Float = 0
        for s in samples { sum += s * s; peak = max(peak, abs(s)) }
        let rms = samples.isEmpty ? 0 : (sum / Float(samples.count)).squareRoot()
        blocks.append((rms > 0 ? 20 * log10(rms) : -160, peak))
        if blocks.count > Self.window { blocks.removeFirst() }
    }

    /// The meter's fill, 0...1: the latest block on a -60...0 dBFS scale.
    var fraction: Double { Double(min(1, max(0, ((blocks.last?.db ?? -160) + 60) / 60))) }

    /// Judged on the loudest recent block, so pauses between words do not read as "too quiet".
    var verdict: MicVerdict {
        guard blocks.count >= Self.settle, let loudest = blocks.map(\.db).max() else { return .listening }
        if loudest < Self.silenceDB { return .noSignal }
        if loudest > Self.loudDB || blocks.filter({ $0.peak >= Self.clip }).count >= 3 { return .tooLoud }
        return loudest < Self.quietDB ? .tooQuiet : .good
    }
}
