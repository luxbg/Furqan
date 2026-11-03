import Foundation
import os

/// Live recitation: mic capture -> silence detector + tier0 ASR -> tracker -> the page masks and the control bar.
///
/// `nonisolated` so its background loop can call the blocking ASR decode without hopping through the main actor; only
/// the `barState` writes hop back via `@MainActor`.
nonisolated final class RecitationSession {
    private let audio: AudioSource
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
    private var finalWords: [String] = []
    private var published: TrackerSnapshot?
    /// Reveal button presses waiting for the loop, which owns the tracker.
    private let revealLock = NSLock()
    private var revealRequests = 0
    /// Where recordings go; nil = off. Default: the real folder when the "keep recordings" setting is on.
    private let recordingFolder: () async throws -> URL?
    private var recording: SessionRecording?
    /// Called once, from the loop's thread, after the loop ends: the finished recording, or why there is none.
    /// nil result = recording is off. The caller stores `audioPath` on the session row. Set before `start()`.
    // TODO(#29, #32): wire onRecording when the session row is saved. Until then nothing links a recording to a row and
    // `RecordingStore.sweep` deletes it after `RecordingStore.orphanGrace` (24 h).
    var onRecording: (@Sendable (Result<Recording, Error>?) -> Void)?

    init(audio: AudioSource = MicrophoneCapture(), barState: RecitationBarState,
         recordingFolder: @escaping () async throws -> URL? = {
             try RecordingStore.defaultFolder(keep: await MainActor.run { AppSettings.shared.keepRecordings })
         }) {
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
            let model = RecitationResources.load().1
            guard !Task.isCancelled else { loopExited.signal(); return }
            let shadow = RecitationResources.shadowModel()
            let tracker = RecitationTracker(reference: RecitationResources.reference(), config: .live)
            guard !Task.isCancelled else { loopExited.signal(); return }
            do {
                try await audio.start()
            } catch {
                print("MicrophoneCapture failed to start: \(error)")
                loopExited.signal()
                await MainActor.run { barState.endRecording() }
                return
            }
            guard !Task.isCancelled else {
                audio.stop()
                loopExited.signal()
                return
            }
            recording = await SessionRecording(folder: recordingFolder)
            let locating = tracker.snapshot
            await MainActor.run {
                barState.tracking = locating
                barState.startRecording()
            }

            self.tracker = tracker
            self.asr = Tier0ASR(model: model, shadowModel: shadow)
            while !Task.isCancelled {
                didFeed = false
                tick()
                if !didFeed { try? await Task.sleep(nanoseconds: 50_000_000) }
            }
            finish()
            audio.stop()
            loopExited.signal() // the models are free; finalising the recording does not need them
            if let recording { await recording.finishAndReport(to: onRecording) } else { onRecording?(nil) }
            RecordingStore.sweepInBackground()
            await MainActor.run { barState.isPreparing = false }
        }
    }

    func revealNext() {
        revealLock.withLock { revealRequests += 1 }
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
        }
        RecitationResources.shutdown()
    }

    private func tick() {
        let reveals = revealLock.withLock {
            defer { revealRequests = 0 }
            return revealRequests
        }
        for _ in 0..<reveals { tracker?.revealNext() }
        if reveals > 0 { publish() }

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
        for event in detector.process(chunk, start: start) { tracker?.silence(event) }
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
    private static var trackerReference: TrackerReference?

    /// Second model instance for tier0's shadow window (decodes the next window ahead of a cut).
    static func shadowModel() -> CausalWhisperModel {
        lock.lock()
        defer { lock.unlock() }
        if let shadow { return shadow }
        let m = CausalWhisperModel()
        shadow = m
        return m
    }

    /// Frees the whisper models (see `CausalWhisperModel.close`). Waits out a model still loading, via the lock.
    static func shutdown() {
        lock.lock()
        defer { lock.unlock() }
        cached?.1.close()
        shadow?.close()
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
