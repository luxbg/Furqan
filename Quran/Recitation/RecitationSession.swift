import Foundation

/// Orchestrates live recitation: mic capture -> Whisper re-decode of a
/// rolling window -> `RecitationStateMachine` (strict word-level tracker) ->
/// `RecitationProgressTracker` projection for the mushaf UI.
///
/// Pipeline per decode: transcript -> words (muqatta'at letter names
/// folded, hallucination loops collapsed) -> cold start: `AyahAligner
/// .identifyAyah` locks the machine; locked: `observedTail` after the
/// anchor -> `HypothesisStabilizer` (only words agreed by two consecutive
/// decodes, or all of them after trailing silence) -> `machine.process`.
///
/// The machine is strict: a wrong/skipped/tashkeel-diff word halts at the
/// frontier and nothing past it reveals until that word is recited
/// correctly. Jumping to an unrelated part of the Quran requires an
/// explicit pause -> resume (polled from `barState.isPaused`); unrelated
/// speech while locked is simply ignored.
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
    /// Word-level streaming layer between Whisper and the tracker: committed words only ever append, the
    /// unsettled tail is shown as a provisional preview.
    private var engine: StreamingEngine?
    private var wasPaused = false
    /// Set by `tick` when it ran a decode; the loop only idles-sleeps otherwise.
    private var didDecode = false
    /// Total samples the mic had at the last decode - skip re-decoding until
    /// enough new audio has arrived to matter.
    private var lastDecodedTotal = 0
    private var lastTranscript = ""
    private var lastMinTokenP: Float?
    private var lastDispatched = RecitationProgressSnapshot.empty
    /// Ayah index of the most recently logged recited word.
    private var lastPrintedAyahIndex: Int?

    private let strictness = RecitationStrictness()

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
        resetTracking()
        wasPaused = false
        lastDecodedTotal = 0
        lastTranscript = ""

        let barState = barState
        loopTask = Task {
            // Models first (the slow part; cached after the first
            // session), then the mic, then flip the UI to recording - so
            // the button shows loading until the pipeline can actually
            // keep up, and no stale audio is buffered during the load.
            let (database, transcriber) = RecitationResources.load()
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
            self.engine = StreamingEngine(decoder: transcriber)
            while !Task.isCancelled {
                // Decode-bound: no fixed sleep - a new decode starts as
                // soon as the last one finishes (tick idles itself when no
                // new audio has arrived).
                didDecode = false
                await tick(database: database, transcriber: transcriber)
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

    private func resetTracking() {
        tracker?.reset()
        engine?.reset()
        lastPrintedAyahIndex = nil
        lastDispatched = .empty
    }

    private func tick(database: QuranDatabase, transcriber: QuranTranscriber) async {
        let isPaused = barState.isPaused

        if isPaused, !wasPaused {
            wasPaused = true
            audio.stop()
            return
        }
        if !isPaused, wasPaused {
            wasPaused = false
            lastDecodedTotal = 0
            lastTranscript = ""
            // A pause/resume is how the reciter signals "I'm jumping to an
            // unrelated part of the Quran" - everything from before the
            // pause resets exactly like a fresh session start.
            resetTracking()
            dispatch(.empty)
            do {
                try await audio.start()
            } catch {
                print("MicrophoneCapture failed to resume: \(error)")
            }
            return
        }
        guard !isPaused else { return }

        let (allSamples, total) = audio.snapshot()
        guard !allSamples.isEmpty else { return }
        // ~0.25s of new audio before another decode is worth it.
        guard total - lastDecodedTotal >= 1_600 else { return }
        lastDecodedTotal = total
        // The engine owns the speech gate, the 8 s padded window and the agreement logic; it decodes only when
        // there is speech, and settles the tail when the speaker stops.
        guard let engine, let tracker else { return }
        let decodeStart = Date()
        guard let update = engine.poll(samples: allSamples, total: total) else { return }
        let decodeMs = Int(Date().timeIntervalSince(decodeStart) * 1000)
        didDecode = update.ms > 0
        let windowSeconds = 8
        lastTranscript = update.raw
        if update.ms > 0 {
            let pending = zip(update.cur, update.curP).map { String(format: "%@(%.2f)", $0, $1) }.joined(separator: " ")
            print("[stream] \(update.ms)ms committed=\(engine.committed.count) skipped=\(update.skipped) why=\(update.why) pending: \(pending)")
        }

        let shown = engine.committed.suffix(12).joined(separator: " ")
        let provisional = engine.preview.joined(separator: " ")
        let barState = barState
        Task { @MainActor in
            barState.liveTranscript = shown
            barState.liveProvisional = provisional
        }

        // Committed words are append-only, so the transcript fed to the tracker is just their tail; feeding it
        // again on the next tick gives the stabilizer its second agreeing decode.
        let events = tracker.ingest(
            transcript: engine.committed.suffix(40).joined(separator: " "),
            trailingSilence: update.trailingSilence || SpeechActivity.hasTrailingSilence(allSamples), currentPages: currentPages()
        )
        if !events.isEmpty { print("[latency] decode=\(decodeMs)ms window=\(windowSeconds)s") }
        log(events, database: database)
        publish(tracker.snapshot())
    }

    private func log(_ events: [RecitationTracker.Event], database: QuranDatabase) {
        let flat = database.flatWords
        for event in events {
            switch event {
            case .identified(let index, let provisional):
                let ayah = database.ayahs[flat[index].ayahIndex]
                print("[ayah] identified\(provisional ? " (provisional)" : "") \(ayah.surah):\(ayah.ayahNumber)  \(ayah.textUthmani)")
                lastPrintedAyahIndex = nil
            case .reopened:
                print("[ayah] reopening identification, previous guess didn't hold")
            case .recited(let index):
                let word = flat[index]
                let ayah = database.ayahs[word.ayahIndex]
                if lastPrintedAyahIndex != word.ayahIndex {
                    print("[ayah] advancing to \(ayah.surah):\(ayah.ayahNumber)")
                    lastPrintedAyahIndex = word.ayahIndex
                }
                print("  \u{2713} \(ayah.surah):\(ayah.ayahNumber) word \(word.wordIndexInAyah + 1)/\(ayah.groundTruthWords.count): \"\(word.groundTruth)\"")
            case .halted(let index, let reason, let heard):
                guard index < flat.count else { continue }
                let word = flat[index]
                let ayah = database.ayahs[word.ayahIndex]
                let p = lastMinTokenP.map { String(format: " minTokenP=%.2f", $0) } ?? ""
                print("  \u{2717} \(ayah.surah):\(ayah.ayahNumber) word \(word.wordIndexInAyah + 1) \(Self.describe(reason)): expected \"\(word.groundTruth)\", heard \"\(heard)\"\(p)")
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
        Task { @MainActor in
            onProgress(snapshot)
            if let page = snapshot.activePage {
                onPageJump(page)
            }
        }
    }
}

/// Database + Whisper model, loaded once per process (the model load and
/// Metal warm-up take seconds) and reused by every session.
nonisolated enum RecitationResources {
    private static let lock = NSLock()
    private static var cached: (QuranDatabase, QuranTranscriber)?

    static func load() -> (QuranDatabase, QuranTranscriber) {
        lock.lock()
        defer { lock.unlock() }
        if let cached { return cached }
        let loaded = (QuranDatabase(), QuranTranscriber())
        cached = loaded
        return loaded
    }
}
