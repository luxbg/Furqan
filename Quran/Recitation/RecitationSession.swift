import Foundation
import os

/// Live recitation: mic capture -> silence detector + tier0 ASR -> tracker -> the page masks and the control bar.
///
/// `nonisolated` so its background loop can call the blocking ASR decode without hopping through the main actor; only
/// the `barState` writes hop back via `@MainActor`.
nonisolated final class RecitationSession {
    private let audio: AudioSource
    /// nil = no model. Otherwise builds the recogniser once the mic has started (tests pass a stub that is never called).
    private let loadModels: () -> (() -> Tier0ASR)?
    private let barState: RecitationBarState

    private var loopTask: Task<Void, Never>?
    /// Signalled when the loop is done with the models (before the recording is finalised and its final main-actor hop, so a main-thread wait can't deadlock).
    private let loopExited = DispatchSemaphore(value: 0)
    private static let current = OSAllocatedUnfairLock<WeakSession>(initialState: WeakSession())
    private struct WeakSession { weak var session: RecitationSession? }
    private var asr: Tier0ASR?
    private var detector = SilenceDetector(config: .live)
    private var tracker: RecitationTracker?
    /// Samples already fed to the detector and the ASR.
    private var fed = 0
    /// Set by `tick` when it fed audio; the loop only idle-sleeps otherwise.
    private var didFeed = false
    /// The last silence event said the reciter is quiet now.
    private var quiet = false
    private var finalWords: [String] = []
    private var published: TrackerSnapshot?
    /// Where recordings go; nil = off. Default: the real folder when the "keep recordings" setting is on.
    private let recordingFolder: () async throws -> URL?
    private var recording: SessionRecording?
    /// Called once, from the loop's thread, after the loop ends: the finished recording, or why there is none.
    /// nil result = recording is off. The caller stores `audioPath` on the session row. Set before `start()`.
    var onRecording: (@Sendable (Result<Recording, Error>?) -> Void)?

    /// Everything the History row needs, handed over once the recording is closed.
    struct Finished: Sendable {
        var recording: Result<Recording, Error>?
        var snapshot: TrackerSnapshot?
        var date: Date
        var duration: Double
    }
    /// Called once on the loop's thread, after `onRecording`, and runs to completion before the session counts as finished: the
    /// app saves the History row here, so quitting (which waits for it, see `shutdown`) cannot lose the session.
    var onFinished: (@Sendable (Finished) -> Void)?
    private let persisted = DispatchSemaphore(value: 0)
    private let recordingOutcome = OSAllocatedUnfairLock<Result<Recording, Error>??>(initialState: nil)
    private var startedAt = Date()

    init(audio: AudioSource = MicrophoneCapture(), barState: RecitationBarState,
         recordingFolder: @escaping () async throws -> URL? = {
             try RecordingStore.defaultFolder(keep: await MainActor.run { AppSettings.shared.keepRecordings })
         },
         loadModels: @escaping () -> (() -> Tier0ASR)? = {
             guard let model = RecitationResources.load().1, let shadow = RecitationResources.shadowModel() else { return nil }
             return { Tier0ASR(model: model, shadowModel: shadow) }
         }) {
        self.loadModels = loadModels
        self.audio = audio
        self.recordingFolder = recordingFolder
        self.barState = barState
    }

    func start() {
        setvbuf(stdout, nil, _IOLBF, 0)    // line-buffered: a log redirected to a file keeps up with the session

        let barState = barState
        Self.current.withLock { $0.session = self }
        loopTask = Task {
            // Models first (the slow part; cached after the first session), then the mic, then flip the UI to
            // recording - so the button shows loading until the pipeline can keep up.
            guard let makeASR = loadModels() else {  // no model: fail safely, no recording, and say so
                loopExited.signal(); persisted.signal()
                await MainActor.run { barState.failToStart(.modelMissing) }
                return
            }
            guard !Task.isCancelled else { loopExited.signal(); persisted.signal(); return }
            var config = TrackerConfig.live
            config.strictness = await MainActor.run { AppSettings.shared.strictness }  // read at start: a change applies to the next session
            let tracker = RecitationTracker(reference: RecitationResources.reference(), config: config)
            guard !Task.isCancelled else { loopExited.signal(); persisted.signal(); return }
            do {
                try await audio.start()
            } catch {
                print("MicrophoneCapture failed to start: \(error)")
                loopExited.signal(); persisted.signal()
                await MainActor.run { barState.failToStart(StartFailure.from(audioError: error)) }
                return
            }
            guard !Task.isCancelled else {
                audio.stop()
                loopExited.signal(); persisted.signal()
                return
            }
            recording = await SessionRecording(folder: recordingFolder)
            let locating = tracker.snapshot
            await MainActor.run {
                barState.tracking = locating
                barState.startRecording()
            }
            startedAt = Date()

            self.tracker = tracker
            self.asr = makeASR()
            while !Task.isCancelled {
                didFeed = false
                tick()
                if !didFeed { try? await Task.sleep(nanoseconds: 50_000_000) }
            }
            let ended = Date()
            finish()
            audio.stop()
            loopExited.signal() // the models are free; finalising the recording does not need them
            let outcome = recordingOutcome, forward = onRecording
            if let recording { await recording.finishAndReport { r in outcome.withLock { $0 = .some(r) }; forward?(r) } } else { forward?(nil) }
            onFinished?(Finished(recording: outcome.withLock { $0 } ?? nil, snapshot: self.tracker?.snapshot, date: startedAt,
                                 duration: ended.timeIntervalSince(startedAt)))
            persisted.signal()  // before the main-actor hop below, so a main-thread wait in `shutdown` cannot deadlock
            RecordingStore.sweepInBackground()
            await MainActor.run { barState.isPreparing = false }
        }
    }

    func stop() {
        loopTask?.cancel()
        loopTask = nil
    }

    /// App quit: stop the running session, wait for its loop to let go of the models, then free them so `exit()`
    /// finds no live whisper context.
    static func shutdown() {
        if let session = current.withLock({ $0.session }) {
            session.stop()
            _ = session.loopExited.wait(timeout: .now() + 3)
            // Let the recording finalise; on timeout the file stays `.partial.m4a` and the next launch's sweep removes it.
            _ = session.recording?.waitUntilFinished(timeout: 3)
            // And the History row: written by `onFinished` right after the file closes. On timeout the session is lost like a
            // partial file; the audio then waits for the orphan sweep.
            _ = session.persisted.wait(timeout: .now() + 3)
        }
        RecitationResources.shutdown()
    }

    private func tick() {
        let (samples, total) = audio.snapshot()
        let count = min(total - fed, samples.count)
        // Chunks are 300 ms; polling every ~50 ms keeps the added wait small.
        guard count >= 800, let asr else { return }
        let chunk = Array(samples.suffix(count))
        let start = total - count
        fed = total
        didFeed = true
        recording?.append(chunk, start: start)
        // Silence first: an update's stop decisions need the silences up to its audio.
        for event in detector.process(chunk, start: start) {
            tracker?.silence(event)
            quiet = event.end == nil
        }
        if !quiet { Task { @MainActor [barState] in barState.speechHeard() } }  // dismisses the stall nudge; touches no score
        if let update = asr.push(chunk) {
            tracker?.asr(update)
            finalWords = (finalWords + update.final.map(\.text)).suffix(12)
            let shown = finalWords.joined(separator: " ")
            let provisional = update.tentative.map(\.text).joined(separator: " ")
            let barState = barState
            Task { @MainActor in
                barState.liveTranscript = shown
                barState.liveProvisional = provisional
            }
        }
        tracker?.clock(total)
        publish()
    }

    /// Stop pressed: the last audio, a second of silence to flush the decoder, then everything is committed.
    private func finish() {
        tick()
        if let update = asr?.push([Float](repeating: 0, count: 16_000)) { tracker?.asr(update) }
        tracker?.end()
        publish()
    }

    private func publish() {
        guard let snapshot = tracker?.snapshot, snapshot != published else { return }
        published = snapshot
        let barState = barState
        Task { @MainActor in barState.tracking = snapshot }
    }
}

/// Database + streaming Whisper model, loaded once per process (the model
/// load and Metal warm-up take seconds) and reused by every session.
nonisolated enum RecitationResources {
    private static let lock = NSLock()
    private static var cached: (QuranDatabase, CausalWhisperModel?)?

    /// The model is nil when it is missing from the bundle or fails to load; the database is always there.
    static func load() -> (QuranDatabase, CausalWhisperModel?) {
        lock.lock()
        defer { lock.unlock() }
        if let cached, cached.1 != nil { return cached }
        // A failed model load is not kept: the next session tries again (the database is reused).
        let loaded = (cached?.0 ?? QuranDatabase(), CausalWhisperModel())
        cached = loaded
        return loaded
    }

    private static var shadow: CausalWhisperModel?
    private static var trackerReference: TrackerReference?

    /// Second whisper state for tier0's shadow window (decodes the next window ahead of a cut), on the main model's
    /// weights: call `load()` first.
    static func shadowModel() -> CausalWhisperModel? {
        lock.lock()
        defer { lock.unlock() }
        if let shadow { return shadow }
        guard let main = cached?.1, let m = CausalWhisperModel(sharing: main) else { return nil }
        shadow = m
        return m
    }

    /// Frees the whisper models (see `CausalWhisperModel.close`). Waits out a model still loading, via the lock.
    static func shutdown() {
        lock.lock()
        defer { lock.unlock() }
        shadow?.close()  // before the context it shares
        cached?.1?.close()
    }

    /// The tracker's parsed copy of the Quran text.
    static func reference() -> TrackerReference {
        let database = load().0
        lock.lock()
        defer { lock.unlock() }
        if let trackerReference { return trackerReference }
        let reference = TrackerReference(database: database)
        trackerReference = reference
        return reference
    }
}
