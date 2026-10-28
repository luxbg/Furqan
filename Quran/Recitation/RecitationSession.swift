import Foundation

/// Orchestrates live recitation: mic capture -> causal streaming Whisper
/// (`LiveASR`: rolling window or pause segments) -> `RecitationTracker` (identification, then word-by-word `TrackState`)
/// -> `RecitationProgressTracker` projection for the mushaf UI.
///
/// Once locked, Quran text far from where the reciter is (more than an ayah ahead, another surah) is ignored:
/// moving elsewhere means ending the session and starting a new one.
///
/// `nonisolated` so its background tick loop can call the blocking ASR
/// decode without hopping through the main actor; only the UI-facing
/// `barState`/`onProgress`/`onPageJump` writes hop back via `@MainActor`.
nonisolated final class RecitationSession {
    private let audio: AudioSource
    private let currentPages: () -> ClosedRange<Int>
    private let barState: RecitationBarState
    private let onProgress: @MainActor (RecitationProgressSnapshot) -> Void
    private let onPageJump: @MainActor (Int) -> Void

    private var loopTask: Task<Void, Never>?

    private var tracker: RecitationTracker?
    /// Streaming ASR between the mic and the tracker: committed words, plus the open segment's last word as a
    /// provisional preview (it can still change).
    private var asr: LiveASR?
    /// Which front end `asr` is (`RecitationBarState.isRolling` when it was made): a toggle mid-session swaps it.
    private var asrRolling = true
    /// Set by `tick` when it ran a decode; the loop only idles-sleeps otherwise.
    private var didDecode = false
    /// Total samples the mic had at the last decode - skip re-decoding until
    /// enough new audio has arrived to matter.
    private var lastDecodedTotal = 0
    private var lastTranscript = ""
    private var lastDispatched = RecitationProgressSnapshot.empty
    /// Ayah index of the most recently logged recited word.
    private var lastPrintedAyahIndex: Int?

    private let strictness = RecitationStrictness()
    private let dismissLock = NSLock()
    private var pendingDismissals: [Int] = []

    /// UI -> tick loop: the reciter says this counted mistake was not one. Applied on the next tick.
    func dismissMistake(flatIndex: Int) {
        dismissLock.lock()
        pendingDismissals.append(flatIndex)
        dismissLock.unlock()
    }

    private func applyDismissals() {
        dismissLock.lock()
        let indices = pendingDismissals
        pendingDismissals = []
        dismissLock.unlock()
        guard !indices.isEmpty, let tracker else { return }
        for index in indices { tracker.dismissMistake(flatIndex: index) }
        publish(tracker.snapshot())
    }

    init(
        audio: AudioSource = MicrophoneCapture(),
        currentPages: @escaping () -> ClosedRange<Int>,
        barState: RecitationBarState,
        onProgress: @escaping @MainActor (RecitationProgressSnapshot) -> Void,
        onPageJump: @escaping @MainActor (Int) -> Void
    ) {
        self.audio = audio
        self.currentPages = currentPages
        self.barState = barState
        self.onProgress = onProgress
        self.onPageJump = onPageJump
    }

    func start() {
        setvbuf(stdout, nil, _IOLBF, 0)    // line-buffered: a log redirected to a file keeps up with the session
        resetTracking()
        lastDecodedTotal = 0
        lastTranscript = ""

        let barState = barState
        loopTask = Task {
            // Models first (the slow part; cached after the first
            // session), then the mic, then flip the UI to recording - so
            // the button shows loading until the pipeline can actually
            // keep up, and no stale audio is buffered during the load.
            let (database, model) = RecitationResources.load()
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

            let tracker = RecitationTracker(database: database)
            tracker.strictness = strictness
            self.tracker = tracker
            self.asr = makeASR(model: model)
            while !Task.isCancelled {
                // Decode-bound: no fixed sleep - a new decode starts as
                // soon as the last one finishes (tick idles itself when no
                // new audio has arrived).
                didDecode = false
                await tick(database: database)
                if !didDecode { try? await Task.sleep(nanoseconds: 50_000_000) }
            }
        }
    }

    func stop() {
        // Keep the last ~30 s of audio so a misbehaving recitation can be replayed (QURAN_AUDIO_FILE in StreamingEngineTests).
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

    private func resetTracking() {
        asr?.reset()
        lastPrintedAyahIndex = nil
        lastDispatched = .empty
    }

    private func tick(database: QuranDatabase) async {
        applyDismissals()
        let (allSamples, total) = audio.snapshot()
        guard !allSamples.isEmpty else { return }
        // Chunks are 600 ms; polling every ~50 ms keeps the added wait small.
        guard total - lastDecodedTotal >= 800 else { return }
        lastDecodedTotal = total
        guard var asr, var tracker else { return }
        if barState.isRolling != asrRolling {
            asr = makeASR(model: RecitationResources.load().1)
            self.asr = asr
            // the new front end's words start over: so does tracking
            tracker = RecitationTracker(database: database)
            tracker.strictness = strictness
            self.tracker = tracker
            resetTracking()
            dispatch(.empty)
        }
        tracker.strictness.haltOnMistake = barState.isStrict
        let update = asr.poll(samples: allSamples, total: total)
        didDecode = update.chunks > 0
        let decodeMs = update.ms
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

        // The tracker gets every word including the open segment's unfinished last one: it only counts mistakes on
        // settled words, but shows a right word as soon as it is heard. Raw-audio silence only counts once the decoder
        // has had a chunk to hear it (else a pause judges a word whose last letters are still in the next chunk) and the
        // reciter is still quiet now (else a word started right after the pause is judged half-heard).
        let events = tracker.ingest(
            words: update.committed + update.preview, pauseAfter: update.pauseAfter,
            trailingSilence: update.trailingSilence || (SpeechActivity.hasTrailingSilence(allSamples) && SpeechActivity.hasTrailingSilence(Array(allSamples.dropLast(asr.chunkMs * 16 + 400)))), currentPages: currentPages()
        )
        if !events.isEmpty { print("[latency] chunk=\(decodeMs)ms") }
        log(events, database: database)
        publish(tracker.snapshot())
    }

    private func log(_ events: [RecitationTracker.Event], database: QuranDatabase) {
        let flat = database.flatWords
        for event in events {
            switch event {
            case .identified(let index):
                let ayah = database.ayahs[flat[index].ayahIndex]
                print("[ayah] identified \(ayah.surah):\(ayah.ayahNumber)  \(ayah.textUthmani)")
                lastPrintedAyahIndex = nil
            case .recited(let index):
                let word = flat[index]
                let ayah = database.ayahs[word.ayahIndex]
                if lastPrintedAyahIndex != word.ayahIndex {
                    print("[ayah] advancing to \(ayah.surah):\(ayah.ayahNumber)")
                    lastPrintedAyahIndex = word.ayahIndex
                }
                print("  \u{2713} \(ayah.surah):\(ayah.ayahNumber) word \(word.wordIndexInAyah + 1)/\(ayah.groundTruthWords.count): \"\(word.groundTruth)\"")
            case .mistake(let index, let reason, let heard):
                guard index < flat.count else { continue }
                let word = flat[index]
                let ayah = database.ayahs[word.ayahIndex]
                print("  \u{2717} \(ayah.surah):\(ayah.ayahNumber) word \(word.wordIndexInAyah + 1) \(Self.describe(reason)): expected \"\(word.groundTruth)\", heard \"\(heard)\"")
            case .resumed, .shown:
                break
            }
        }
    }

    private static func describe(_ reason: HaltReason) -> String {
        switch reason {
        case .wrongWord: return "wrong word"
        case .skippedWord: return "skipped word"
        case .tashkeel: return "wrong tashkeel"
        case .addedWord: return "added word before"
        }
    }

    private func publish(_ snapshot: RecitationProgressSnapshot) {
        guard snapshot != lastDispatched else { return }
        lastDispatched = snapshot
        dispatch(snapshot)
    }

    private func dispatch(_ snapshot: RecitationProgressSnapshot) {
        let onProgress = onProgress
        let onPageJump = onPageJump
        let barState = barState
        Task { @MainActor in
            onProgress(snapshot)
            if snapshot.activePage != nil {
                barState.accuracy = snapshot.accuracy
                barState.mistakes = snapshot.mistakeCount
            }
            if let page = snapshot.activePage {
                onPageJump(page)
            }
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
