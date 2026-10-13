import AVFoundation

/// Where `RecitationSession` gets 16 kHz mono samples from: the live mic,
/// or a recorded file for replay/testing.
nonisolated protocol AudioSource: AnyObject {
    func start() async throws
    func stop()
    /// Rolling window of recent samples (oldest first) and the monotonic
    /// count of samples ever produced since `start`.
    func snapshot() -> (samples: [Float], totalAppended: Int)
}

extension MicrophoneCapture: AudioSource {}

/// Plays a recorded file back as if it were live: `snapshot()` reveals
/// samples according to wall-clock time since `start()` (scaled by
/// `speed`), with the same rolling 30 s window as the mic.
nonisolated final class FileAudioSource: AudioSource {
    private let samples: [Float]
    private let speed: Double
    private let maxWindow = 16_000 * 30
    private var startedAt: Date?

    init(url: URL, speed: Double = 1) throws {
        samples = try WAVLoader.load(url: url)
        self.speed = speed
    }

    init(samples: [Float], speed: Double = 1) {
        self.samples = samples
        self.speed = speed
    }

    func start() async throws { startedAt = Date() }
    func stop() { startedAt = nil }

    func snapshot() -> (samples: [Float], totalAppended: Int) {
        guard let startedAt else { return ([], 0) }
        let n = min(samples.count, Int(Date().timeIntervalSince(startedAt) * speed * 16_000))
        let from = max(0, n - maxWindow)
        return (Array(samples[from..<n]), n)
    }
}

enum WAVLoader {
    /// Decodes any AVFoundation-readable audio file to 16 kHz mono Float32.
    static func load(url: URL) throws -> [Float] {
        let file = try AVAudioFile(forReading: url)
        let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!
        guard let converter = AVAudioConverter(from: file.processingFormat, to: target),
              let input = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))
        else { throw CocoaError(.fileReadCorruptFile) }
        try file.read(into: input)

        let capacity = AVAudioFrameCount(Double(file.length) * 16_000 / file.processingFormat.sampleRate) + 1024
        guard let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        var consumed = false
        var error: NSError?
        converter.convert(to: output, error: &error) { _, status in
            if consumed {
                status.pointee = .endOfStream
                return nil
            }
            consumed = true
            status.pointee = .haveData
            return input
        }
        if let error { throw error }
        guard let data = output.floatChannelData else { throw CocoaError(.fileReadCorruptFile) }
        return Array(UnsafeBufferPointer(start: data[0], count: Int(output.frameLength)))
    }
}

/// Energy VAD over 100 ms frames, shared by the live loop and offline replay.
enum SpeechActivity {
    /// True when the newest ~0.4 s is below the speech threshold.
    static func hasTrailingSilence(_ samples: [Float]) -> Bool {
        guard let (rms, threshold) = frameEnergies(samples), rms.count >= 4 else { return false }
        return !rms.prefix(4).contains { $0 > threshold }
    }

    /// Speech energy somewhere in roughly the last second. Threshold is
    /// relative to the window's own noise floor with an absolute minimum.
    static func hasRecentSpeech(_ samples: [Float]) -> Bool {
        guard let (rms, threshold) = frameEnergies(samples) else { return false }
        return rms.prefix(10).contains { $0 > threshold }
    }

    /// Per-100ms RMS (newest first) of the last 8s plus the speech threshold.
    private static func frameEnergies(_ samples: [Float]) -> (rms: [Float], threshold: Float)? {
        let frame = 1_600
        let window = Array(samples.suffix(16_000 * 8))
        guard window.count >= frame else { return nil }
        var rms: [Float] = []
        var i = window.count
        while i - frame >= 0 {
            var sum: Float = 0
            for v in window[(i - frame)..<i] { sum += v * v }
            rms.append((sum / Float(frame)).squareRoot())
            i -= frame
        }
        return (rms, max(0.012, (rms.min() ?? 0) * 3))
    }
}
