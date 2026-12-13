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
    /// Called once when the session is done with what `loadModels` gave it (non-nil only).
    private let releaseModels: () -> Void
    private let barState: RecitationBarState

    private var loopTask: Task<Void, Never>?
    /// Signalled when the loop is done with the models (before the recording is finalised and its final main-actor hop, so a main-thread wait can't deadlock).
    private let loopExited = DispatchSemaphore(value: 0)
    private static let current = OSAllocatedUnfairLock<WeakSession>(initialState: WeakSession())
    private struct WeakSession { weak var session: RecitationSession? }
    /// A session is running or still finishing (the Audio pane keeps its meter off the mic meanwhile).
    static var isActive: Bool { current.withLock { $0.session != nil } }
    private var asr: Tier0ASR?
    private var detector = SilenceDetector(config: .live)
    private var tracker: RecitationTracker?
    private var powerLog = PowerLog()
    /// Samples already fed to the detector and the ASR.
    private var fed = 0
    /// Set by `tick` when it fed audio; the loop only idle-sleeps otherwise.
    private var didFeed = false
    /// The last silence event said the reciter is quiet now.
    private var quiet = false
    private var finalWords: [String] = []
    private var published: TrackerSnapshot?
    private var alertGate = MistakeAlertGate()
    /// Words the reciter marked correct while reciting: a user override kept beside the tracker, never fed to it.
    private let corrected = OSAllocatedUnfairLock(initialState: Set<Int>())
    func setCorrected(_ flat: Int, _ on: Bool) { corrected.withLock { if on { $0.insert(flat) } else { $0.remove(flat) } } }
    /// Done was pressed: mistakes committed from here on make no sound.
    private var finishing = false
    /// Hint key presses (#44) waiting for the loop, which owns the tracker.
    private let hints = OSAllocatedUnfairLock<[Int]>(initialState: [])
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
        /// Red words marked correct during the session (#211): saved as marked-correct, the score counts them.
        var markedCorrect: Set<Int> = []
    }
    /// Called once on the loop's thread, after `onRecording`, and runs to completion before the session counts as finished: the
    /// app saves the History row here, so quitting (which waits for it, see `shutdown`) cannot lose the session.
    var onFinished: (@Sendable (Finished) -> Void)?
    private let persisted = DispatchSemaphore(value: 0)
    /// Called once when the session is over on every path, a cancel while it was still starting too: mic stopped, models let go.
    /// Set before `start()`.
    var onEnded: (@Sendable () -> Void)?
    /// iOS (#60): the audio ended the recitation (call, headset change, backgrounding). Called once, after `stop()` has run: the
    /// session is saved like Done; the caller closes the bar and shows the reason. Set before `start()`.
    var onInterrupted: (@Sendable (AudioInterruption) -> Void)?
    private let recordingOutcome = OSAllocatedUnfairLock<Result<Recording, Error>??>(initialState: nil)
    private var startedAt = Date()

    init(audio: AudioSource = MicrophoneCapture(), barState: RecitationBarState,
         recordingFolder: @escaping () async throws -> URL? = {
             try RecordingStore.defaultFolder(keep: await MainActor.run { AppSettings.shared.keepRecordings })
         },
         loadModels: @escaping () -> (() -> Tier0ASR)? = {
             guard let m = RecitationResources.acquireModels() else { return nil }
             return { Tier0ASR(model: m.main, shadowModel: m.shadow, tuning: .platform) }
         },
         releaseModels: @escaping () -> Void = RecitationResources.releaseModels) {
        self.loadModels = loadModels
        self.releaseModels = releaseModels
        self.audio = audio
        self.recordingFolder = recordingFolder
        self.barState = barState
    }

    func start() {
        setvbuf(stdout, nil, _IOLBF, 0)    // line-buffered: a log redirected to a file keeps up with the session

        let barState = barState
        Self.current.withLock { $0.session = self }
        let ended = onEnded
        loopTask = Task {
            defer { ended?() }  // declared first, so it runs after the models are released
            // Done, or failed to start: no longer active, though the app may still hold this session.
            defer { Self.current.withLock { if $0.session === self { $0.session = nil } } }
            // Models first (the slow part; cached after the first session), then the mic, then flip the UI to
            // recording - so the button shows loading until the pipeline can keep up.
            guard let makeASR = loadModels() else {  // no model: fail safely, no recording, and say so
                loopExited.signal(); persisted.signal()
                await MainActor.run { barState.failToStart(.modelMissing) }
                return
            }
            defer { releaseModels() }  // idle app: no whisper memory
            guard !Task.isCancelled else { loopExited.signal(); persisted.signal(); return }
            var config = TrackerConfig.live
            config.strictness = await MainActor.run { AppSettings.shared.strictness }  // read at start: a change applies to the next session
            let tracker = RecitationTracker(reference: RecitationResources.reference(), config: config)
            guard !Task.isCancelled else { loopExited.signal(); persisted.signal(); return }
            // Before `start()`: an event right after the engine is up must not find no handler.
            let interrupted = onInterrupted
            (audio as? InterruptibleAudio)?.onInterrupt = { [weak self] reason in self?.stop(); interrupted?(reason) }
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
            let reference = RecitationResources.reference()
            asr?.expected = { [weak self] in Self.expected(around: self?.published?.cursor, in: reference) }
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
                                 duration: ended.timeIntervalSince(startedAt), markedCorrect: corrected.withLock { $0 }))
            persisted.signal()  // before the main-actor hop below, so a main-thread wait in `shutdown` cannot deadlock
            RecordingStore.sweepInBackground()
            await MainActor.run { barState.isPreparing = false }
        }
    }

    /// The hint key showed `flat`: the tracker counts it as a mistake on the loop's next tick.
    func hint(_ flat: Int) { hints.withLock { $0.append(flat) } }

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

    /// Words the ASR may re-check a doubtful word against: a few before the cursor (repeats) and the next ones. The
    /// published cursor lags the ASR by up to one update, hence the reach ahead.
    static func expected(around cursor: Int?, in reference: TrackerReference) -> [String] {
        guard let cursor else { return [] }
        return reference.words[max(0, cursor - 3)..<min(reference.words.count, cursor + 6)].map(\.plain)
    }

    private func tick() {
        let pressed = hints.withLock { defer { $0 = [] }; return $0 }
        for flat in pressed { tracker?.hint(flat) }
        if !pressed.isEmpty { publish() }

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
        asr.economy = PowerLog.needsEconomy
        let began = PowerLog.enabled ? DispatchTime.now().uptimeNanoseconds : 0
        let updates = asr.updates(chunk, quiet: quiet)
        if PowerLog.enabled { powerLog.record(ns: DispatchTime.now().uptimeNanoseconds - began, samples: count, quiet: quiet, stats: asr.stats, handovers: asr.handovers, coreML: asr.usesCoreML) }
        for update in updates {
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
        finishing = true
        tick()
        for update in asr?.updates([Float](repeating: 0, count: 16_000)) ?? [] { tracker?.asr(update) }
        tracker?.end()
        publish()
    }

    private func publish() {
        guard let snapshot = tracker?.snapshot, snapshot != published else { return }
        published = snapshot
        if alertGate.fires(snapshot, corrected: corrected.withLock { $0 }), !finishing { Task { @MainActor in MistakeAlert.shared.fire() } }
        let barState = barState
        Task { @MainActor in barState.tracking = snapshot }
    }
}

/// The Quran database (loaded once per process) and the streaming Whisper models, which are held only while a session
/// uses them: the weights and both whisper states (~1.4 GB) are freed between sessions and reloaded at the next start.
nonisolated enum RecitationResources {
    private static let lock = NSLock()
    private static let databaseLock = NSLock()
    private static var cachedDatabase: QuranDatabase?
    private static var models: (main: CausalWhisperModel, shadow: CausalWhisperModel)?
    private static var users = 0
    private static var trackerReference: TrackerReference?

    static func database() -> QuranDatabase {
        databaseLock.lock()  // not `lock`: main-thread callers must not wait out a model load
        defer { databaseLock.unlock() }
        if let cachedDatabase { return cachedDatabase }
        let db = autoreleasepool { QuranDatabase() }  // the build's bridged temporaries go now, not at some later pool drain
        cachedDatabase = db
        return db
    }

    /// A session holds the models (or is loading them: then this waits).
    static var hasModels: Bool {
        lock.lock()
        defer { lock.unlock() }
        return models != nil
    }

    /// The main model and tier0's shadow (a second whisper state on the same weights, decoding the next window ahead
    /// of a cut), loaded if needed; nil when the model is missing from the bundle or fails to load. Pair each non-nil
    /// result with one `releaseModels()`.
    static func acquireModels() -> (main: CausalWhisperModel, shadow: CausalWhisperModel)? {
        lock.lock()
        defer { lock.unlock() }
        if models == nil {
            guard let main = CausalWhisperModel(), let shadow = CausalWhisperModel(sharing: main) else { return nil }
            models = (main, shadow)
        }
        users += 1
        return models
    }

    /// Frees the models once no session holds them (see `CausalWhisperModel.close`). Waits out a model still loading.
    static func releaseModels() {
        lock.lock()
        defer { lock.unlock() }
        guard users > 0 else { return }
        users -= 1
        guard users == 0, let m = models else { return }
        m.shadow.close()  // before the context it shares
        m.main.close()
        models = nil
        CoreMLEncoder.unload()
        malloc_zone_pressure_relief(nil, 0)  // hand the freed whisper heap back to the OS, else it stays in our footprint
    }

    /// App quit: frees the models even if a session still holds them (it has stopped by now).
    static func shutdown() {
        lock.lock()
        defer { lock.unlock() }
        models?.shadow.close()
        models?.main.close()
    }

    /// The tracker's parsed copy of the Quran text.
    static func reference() -> TrackerReference {
        let database = database()
        databaseLock.lock()
        defer { databaseLock.unlock() }
        if let trackerReference { return trackerReference }
        let reference = TrackerReference(database: database)
        trackerReference = reference
        return reference
    }
}
