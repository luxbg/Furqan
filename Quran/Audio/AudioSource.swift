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
