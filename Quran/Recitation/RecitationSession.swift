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
        loopTask?.cancel()
        loopTask = nil
        audio.stop()
    }

    private func resetTracking() {
        tracker?.reset()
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
        // Whisper hallucinates on silence/noise - don't decode unless there
        // was speech energy in roughly the last second (the trailing ~1s
        // lets the final word of an utterance still get its closing decode).
        guard SpeechActivity.hasRecentSpeech(allSamples) else { return }
        // Short window = fast encode/decode. Cold start needs more words to
        // identify the ayah; once tracking, only the recent tail matters
        // (`observedTail` re-anchors on consumed words). 8s, not shorter:
        // measured on real recitation, 5s/6s windows gave 80%/87% of
        // decoded words in the recited text vs 93% at 8s (the cut-off
        // first word and thin context make Whisper hallucinate); 10s+
        // starts looping.
        let windowSeconds = (tracker?.isLocked ?? false) ? 8 : 14
        let samples = Array(allSamples.suffix(16_000 * windowSeconds))
        didDecode = true

        // Always trust the fresh re-decode directly - this is a *rolling*
        // window, so the transcript for "right now" can legitimately be
        // shorter than an earlier tick's; `observedTail`'s anchor search
        // handles it not being append-only.
        let decodeStart = Date()
        let transcription = transcriber.transcribeDetailed(samples: samples)
        let decodeMs = Int(Date().timeIntervalSince(decodeStart) * 1000)
        lastTranscript = transcription.text
        lastMinTokenP = transcription.minTokenProbability

        let displayText = lastTranscript
        let barState = barState
        Task { @MainActor in
            barState.liveTranscript = displayText
        }

        guard let tracker else { return }
        let events = tracker.ingest(
            transcript: lastTranscript, trailingSilence: SpeechActivity.hasTrailingSilence(allSamples), currentPages: currentPages()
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
