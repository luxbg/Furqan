import Foundation

/// Live transcription: mic capture -> causal streaming Whisper (`LiveASR`: rolling window or pause segments) -> the
/// transcript in the control bar. Nothing else: no alignment, no tracking.
///
/// `nonisolated` so its background tick loop can call the blocking ASR decode without hopping through the main actor;
/// only the `barState` writes hop back via `@MainActor`.
nonisolated final class RecitationSession {
    private let audio: AudioSource
    private let barState: RecitationBarState

    private var loopTask: Task<Void, Never>?

    /// Streaming ASR: committed words, plus the open segment's last word as a preview (it can still change).
    private var asr: LiveASR?
    /// Which front end `asr` is (`RecitationBarState.isRolling` when it was made): a toggle mid-session swaps it.
    private var asrRolling = true
    /// Set by `tick` when it ran a decode; the loop only idles-sleeps otherwise.
    private var didDecode = false
    /// Total samples the mic had at the last decode - skip re-decoding until enough new audio has arrived to matter.
    private var lastDecodedTotal = 0

    init(audio: AudioSource = MicrophoneCapture(), barState: RecitationBarState) {
        self.audio = audio
        self.barState = barState
    }

    func start() {
        setvbuf(stdout, nil, _IOLBF, 0)    // line-buffered: a log redirected to a file keeps up with the session
        lastDecodedTotal = 0

        let barState = barState
        loopTask = Task {
            // Model first (the slow part; cached after the first session), then the mic, then flip the UI to
            // recording - so the button shows loading until the pipeline can keep up.
            let model = RecitationResources.load().1
            guard !Task.isCancelled else { return }
            do {
                try await audio.start()
            } catch {
                print("MicrophoneCapture failed to start: \(error)")
                await MainActor.run { barState.endRecording() }
                return
            }
            guard !Task.isCancelled else {
                audio.stop()
                return
            }
            await MainActor.run { barState.startRecording() }

            self.asr = makeASR(model: model)
            while !Task.isCancelled {
                // Decode-bound: a new decode starts as soon as the last one finishes (tick idles itself when no new
                // audio has arrived).
                didDecode = false
                tick()
                if !didDecode { try? await Task.sleep(nanoseconds: 50_000_000) }
            }
        }
    }

    func stop() {
        // Keep the last ~30 s of audio so a misbehaving recitation can be replayed (QURAN_AUDIO_FILE in CausalWhisperTests).
        let (samples, _) = audio.snapshot()
        if samples.count > 16_000 { Self.saveDebugWAV(samples) }
        loopTask?.cancel()
        loopTask = nil
        audio.stop()
    }

    private static func saveDebugWAV(_ samples: [Float]) {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("quran-last-session.wav")
        var data = Data()
        func put<T: FixedWidthInteger>(_ v: T) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
        let pcm = samples.map { Int16(max(-1, min(1, $0)) * 32767) }
        data.append(contentsOf: Array("RIFF".utf8)); put(UInt32(36 + pcm.count * 2)); data.append(contentsOf: Array("WAVEfmt ".utf8))
        put(UInt32(16)); put(UInt16(1)); put(UInt16(1)); put(UInt32(16_000)); put(UInt32(32_000)); put(UInt16(2)); put(UInt16(16))
        data.append(contentsOf: Array("data".utf8)); put(UInt32(pcm.count * 2))
        for v in pcm { put(v) }
        try? data.write(to: url)
        print("[stream] saved last session audio to \(url.path)")
    }

    private func makeASR(model: CausalWhisperModel) -> LiveASR {
        asrRolling = barState.isRolling
        print("[asr] \(asrRolling ? "rolling window" : "pause segments")")
        return asrRolling
            ? RollingStreamingASR(model: model, shadowModel: RecitationResources.shadowModel(), quranWords: RecitationResources.quranWords())
            : CausalStreamingASR(model: model)
    }

    private func tick() {
        let (allSamples, total) = audio.snapshot()
        guard !allSamples.isEmpty else { return }
        // Chunks are 300 ms; polling every ~50 ms keeps the added wait small.
        guard total - lastDecodedTotal >= 800 else { return }
        lastDecodedTotal = total
        guard var asr else { return }
        if barState.isRolling != asrRolling {
            asr = makeASR(model: RecitationResources.load().1)
            self.asr = asr
        }
        let update = asr.poll(samples: allSamples, total: total)
        didDecode = update.chunks > 0
        if update.chunks > 0 {
            print("[causal] \(update.ms)ms/chunk committed=\(update.committed.count) preview=\(update.preview.joined(separator: " "))")
        }

        let shown = update.committed.suffix(12).joined(separator: " ")
        let provisional = update.preview.joined(separator: " ")
        let barState = barState
        Task { @MainActor in
            barState.liveTranscript = shown
            barState.liveProvisional = provisional
        }
    }
}

/// Database + streaming Whisper model, loaded once per process (the model
/// load and Metal warm-up take seconds) and reused by every session.
nonisolated enum RecitationResources {
    private static let lock = NSLock()
    private static var cached: (QuranDatabase, CausalWhisperModel)?

    static func load() -> (QuranDatabase, CausalWhisperModel) {
        lock.lock()
        defer { lock.unlock() }
        if let cached { return cached }
        let loaded = (QuranDatabase(), CausalWhisperModel())
        cached = loaded
        return loaded
    }

    private static var shadow: CausalWhisperModel?
    private static var words: Set<String>?

    /// Second model instance for the rolling window's shadow stream (decodes the next window ahead of a cut).
    static func shadowModel() -> CausalWhisperModel {
        lock.lock()
        defer { lock.unlock() }
        if let shadow { return shadow }
        let m = CausalWhisperModel()
        shadow = m
        return m
    }

    /// Skeletons of every Quran word (glued-muqatta'at check in the rolling window).
    static func quranWords() -> Set<String> {
        let database = load().0
        lock.lock()
        defer { lock.unlock() }
        if let words { return words }
        let w = Set(database.flatWords.map { StreamingText.skeleton($0.groundTruth) })
        words = w
        return w
    }
}
