import AVFoundation

nonisolated struct RecordingError: Error { let message: String }

/// The recordings folder (`Application Support/<bundle>/Recordings`, 0700, excluded from backups) and the only place
/// audio paths are resolved. `SessionRecord.audioPath` holds a file name inside it, never an absolute path.
nonisolated enum RecordingStore {
    /// While recording, the file is `session-<uuid>.partial.m4a`; `finish` renames it to `session-<uuid>.m4a`.
    /// A crash leaves the partial name, which is unplayable (no moov atom) and removed by `sweep`.
    static let partialSuffix = ".partial.m4a"

    /// A recording no session row references is deleted once it is older than this. The caller that saves the row
    /// (#29, #32) has this long to link it; until `onRecording` is wired, every recording is swept after it.
    static let orphanGrace: TimeInterval = 86_400

    /// True when running inside a test bundle (XCTest loaded).
    static var underTest: Bool { NSClassFromString("XCTestCase") != nil || ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil }

    static func path(base: URL?) throws -> URL {
        // `base` replaces Application Support (tests). Without it the real folder is used, which tests must never touch.
        if base == nil, underTest { throw RecordingError(message: "the real recordings folder is off limits under test") }
        let base = try base ?? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        return base.appendingPathComponent(Bundle.main.bundleIdentifier ?? "Furqan", isDirectory: true)
            .appendingPathComponent("Recordings", isDirectory: true)
    }

    /// The recordings folder, created 0700 and excluded from backups if needed.
    static func folder(base: URL? = nil) throws -> URL {
        var dir = try path(base: base)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path) // dir may predate this build
        var values = URLResourceValues(); values.isExcludedFromBackup = true
        try dir.setResourceValues(values)
        return dir
    }

    /// The folder if it already exists; never creates it.
    static func existingFolder(base: URL? = nil) throws -> URL? {
        let dir = try path(base: base)
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: dir.path, isDirectory: &isDir) && isDir.boolValue ? dir : nil
    }

    /// A bare file name: no separators, not "." or "..", no NUL.
    private static func checkName(_ audioPath: String) throws {
        guard !audioPath.isEmpty, audioPath != ".", audioPath != "..", !audioPath.contains("/"), !audioPath.contains("\0") else {
            throw RecordingError(message: "audio path \(audioPath.debugDescription) is not a file name")
        }
    }

    /// Resolves a stored `audioPath` to a file directly inside `folder`, for reading. Throws for anything else (separators,
    /// `..`, absolute paths, a symlink leading out).
    static func resolve(_ audioPath: String, in folder: URL) throws -> URL {
        try checkName(audioPath)
        let dir = folder.resolvingSymlinksInPath()
        let url = dir.appendingPathComponent(audioPath)
        guard url.resolvingSymlinksInPath().deletingLastPathComponent().path == dir.path else {
            throw RecordingError(message: "audio path \(audioPath.debugDescription) leaves the recordings folder")
        }
        return url
    }

    /// Deletes a recording by its stored path. A missing file is not an error. A symlink in the folder is removed itself,
    /// never what it points to, so a planted link cannot get stuck or redirect the delete.
    static func delete(_ audioPath: String, in folder: URL) throws {
        try checkName(audioPath)
        do { try FileManager.default.removeItem(at: folder.resolvingSymlinksInPath().appendingPathComponent(audioPath)) } catch CocoaError.fileNoSuchFile {}
    }

    struct SweepResult { var removed: [String] = []; var failed: [(name: String, error: Error)] = [] }

    /// Housekeeping, run at launch and after a session: deletes stale partials (a crash), recordings older than
    /// `retentionDays` (nil = keep), and orphans no session row references once they are older than `grace` (the
    /// caller may not have saved the row yet). Continues past a failing file. Returns what it removed so the caller
    /// can clear the matching `audio_path` rows (`SessionStore.clearAudioPath`).
    static func sweep(in folder: URL, referenced: Set<String>, retentionDays: Int?, grace: TimeInterval = orphanGrace,
                      partialGrace: TimeInterval = 3_600, now: Date = Date()) throws -> SweepResult {
        if let d = retentionDays { guard d > 0 else { throw RecordingError(message: "days \(d) must be > 0") } }
        var result = SweepResult()
        for url in try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey]) {
            let name = url.lastPathComponent
            guard name.hasSuffix(".m4a") else { continue }
            let age: TimeInterval
            do {
                guard let modified = try url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate else { continue }
                age = now.timeIntervalSince(modified)
            } catch { result.failed.append((name, error)); continue }
            let stale: Bool
            if name.hasSuffix(partialSuffix) { stale = age > partialGrace }
            else if let d = retentionDays, age > Double(d) * 86_400 { stale = true }
            else { stale = !referenced.contains(name) && age > grace }
            guard stale else { continue }
            do { try delete(name, in: folder); result.removed.append(name) } catch { result.failed.append((name, error)) }
        }
        return result
    }

    /// The folder a session records into: nil when "keep recordings" is off, else the real folder.
    static func defaultFolder(keep: Bool) throws -> URL? { keep ? try folder() : nil }

    /// Clears `audio_path` of every row whose file is missing from `folder` (which may not exist): files just removed,
    /// and rows left dangling by an earlier failed clear, so a failure is retried by the next sweep. Continues past
    /// failures and returns them.
    static func reconcile(in folder: URL, store: SessionStore, clear: ((String) throws -> Void)? = nil) throws -> [(name: String, error: Error)] {
        let dir = folder.resolvingSymlinksInPath()
        var failed: [(name: String, error: Error)] = []
        for name in try store.audioPaths().sorted() where (try? checkName(name)) != nil
            && !FileManager.default.fileExists(atPath: dir.appendingPathComponent(name).path) {
            do { try (clear ?? store.clearAudioPath)(name) } catch { failed.append((name, error)) }
        }
        return failed
    }

    /// `sweep`, then `reconcile`. Returns all failures (delete or clear) so nothing is lost silently.
    static func sweepAndClear(in folder: URL, store: SessionStore, retentionDays: Int?, now: Date = Date(),
                              clear: ((String) throws -> Void)? = nil) throws -> [(name: String, error: Error)] {
        let swept = try sweep(in: folder, referenced: try store.audioPaths(), retentionDays: retentionDays, now: now)
        return swept.failed + (try reconcile(in: folder, store: store, clear: clear))
    }

    /// One sweep. With recordings off the folder is not created, but rows pointing at missing files are still cleared.
    static func sweepNow(keep: Bool, retentionDays: Int?, base: URL? = nil, store: () throws -> SessionStore) throws -> [(name: String, error: Error)] {
        let store = try store()
        guard let dir = keep ? try folder(base: base) : try existingFolder(base: base) else {
            return try reconcile(in: try path(base: base), store: store)
        }
        return try sweepAndClear(in: dir, store: store, retentionDays: retentionDays)
    }

    /// The app's own sweep: real folder, real store, retention from settings. Never blocks the caller; failures are
    /// logged. Does nothing under test (it would touch the real history and recordings).
    static func sweepInBackground() {
        guard !underTest else { return }
        Task.detached(priority: .utility) {
            let (keep, days, historyDays) = await MainActor.run { (AppSettings.shared.keepRecordings, AppSettings.shared.deleteRecordingsAfterDays, AppSettings.shared.keepHistoryDays) }
            do {
                // History first: its recordings go with it, so the recording sweep has less to do.
                if historyDays != nil { try HistoryData.applyHistoryRetention(days: historyDays, store: try SessionStore(), folder: try RecordingStore.existingFolder()) }
                for f in try sweepNow(keep: keep, retentionDays: days, store: { try SessionStore() }) {
                    print("Recording sweep failed on a file: \((f.error as NSError).domain) \((f.error as NSError).code)")
                }
            } catch { print("Recording sweep failed: \((error as NSError).domain) \((error as NSError).code)") }
        }
    }
}

nonisolated struct Recording: Equatable {
    /// File name inside the recordings folder; store as `SessionRecord.audioPath`.
    var audioPath: String
    var seconds: Double
}

/// Writes a session's 16 kHz mono samples to a compressed m4a (AAC) on its own serial queue, so encoding and disk
/// I/O never run on the audio thread or the recognition loop. `append` only enqueues.
/// The backlog is bounded (`maxPendingSeconds` of audio); beyond that the recording fails, loudly: `finish` throws and
/// the partial file is deleted. The first error wins and later audio is not written.
nonisolated final class SessionRecorder: @unchecked Sendable { // `file`/`written` live on `queue`; `pending`/`failure` under `lock`
    static let sampleRate = 16_000.0
    static let maxPendingSeconds = 120.0
    private static let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 1, interleaved: false)!

    private let queue = DispatchQueue(label: "SessionRecorder.write", qos: .utility)
    private let lock = NSLock()
    private let partialURL: URL
    private let finalURL: URL
    private let name: String
    private var file: AVAudioFile?
    private var written = 0
    private var pending = 0
    private var failure: Error?

    init(folder: URL) throws {
        let id = UUID().uuidString
        name = "session-\(id).m4a"
        finalURL = folder.appendingPathComponent(name)
        partialURL = folder.appendingPathComponent("session-\(id)\(RecordingStore.partialSuffix)")
        // Created owner-only up front (O_EXCL, mode 0600), so the audio never sits in a more open file.
        let fd = open(partialURL.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard fd >= 0 else { throw RecordingError(message: "create recording: errno \(errno)") }
        close(fd)
        do {
            let settings: [String: Any] = [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: Self.sampleRate,
                                           AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 32_000]
            file = try AVAudioFile(forWriting: partialURL, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
            let mode = (try FileManager.default.attributesOfItem(atPath: partialURL.path)[.posixPermissions] as? NSNumber)?.intValue
            guard mode == 0o600 else { throw RecordingError(message: "recording file mode \(String(describing: mode)) is not 0600") }
        } catch { try? FileManager.default.removeItem(at: partialURL); throw error }
    }

    /// Samples queued but not yet written (tests).
    var pendingSamples: Int { lock.withLock { pending } }

    private func fail(_ error: Error) { lock.withLock { if failure == nil { failure = error } } }

    /// `start` is the sample index of `samples[0]` in the session. A jump forward (the capture window overflowed)
    /// is filled with silence so the file keeps the session's real duration.
    func append(_ samples: [Float], start: Int) {
        enum Admit { case skip, overflow, queued }
        let admit: Admit = lock.withLock {
            guard failure == nil else { return .skip } // already failed: drop quietly, `finish` throws the first error
            if Double(pending + samples.count) > Self.maxPendingSeconds * Self.sampleRate { return .overflow }
            pending += samples.count
            return .queued
        }
        switch admit {
        case .skip: return
        case .overflow: fail(RecordingError(message: "write backlog over \(Int(Self.maxPendingSeconds)) s, recording abandoned")); return
        case .queued: break
        }
        queue.async { [self] in
            defer { lock.withLock { pending -= samples.count } }
            guard lock.withLock({ failure }) == nil, let file else { return }
            do {
                guard start >= written else { throw RecordingError(message: "samples out of order: \(start) < \(written)") }
                try write(file, [Float](repeating: 0, count: start - written))
                try write(file, samples)
            } catch { fail(error) }
        }
    }

    private func write(_ file: AVAudioFile, _ samples: [Float]) throws {
        guard !samples.isEmpty else { return }
        guard let buffer = AVAudioPCMBuffer(pcmFormat: Self.format, frameCapacity: AVAudioFrameCount(samples.count)),
              let data = buffer.floatChannelData else { throw RecordingError(message: "no buffer for \(samples.count) samples") }
        samples.withUnsafeBufferPointer { data[0].update(from: $0.baseAddress!, count: samples.count) }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        try file.write(from: buffer)
        written += samples.count
    }

    /// Waits for the queued audio without blocking a thread, closes the file, renames it to its final name and returns
    /// it; on any earlier error deletes the partial file and throws that error.
    func finish() async throws -> Recording {
        try await withCheckedThrowingContinuation { cont in
            queue.async { [self] in
                file = nil // closing finalises the m4a
                do {
                    if let failure = lock.withLock({ failure }) { throw failure }
                    guard written > 0 else { throw RecordingError(message: "nothing recorded") }
                    try FileManager.default.moveItem(at: partialURL, to: finalURL)
                    cont.resume(returning: Recording(audioPath: name, seconds: Double(written) / Self.sampleRate))
                } catch {
                    try? FileManager.default.removeItem(at: partialURL)
                    cont.resume(throwing: error)
                }
            }
        }
    }
}

/// A session's optional recording: nothing when recordings are off, a failure kept for the caller when the file
/// cannot be created. This is the part of `RecitationSession` that decides what happens to the audio.
nonisolated final class SessionRecording: @unchecked Sendable { // written once in init, then read-only
    private let done = DispatchSemaphore(value: 0)
    private let recorder: SessionRecorder?
    private let openError: Error?

    /// `folder` nil = recordings off.
    init(folder: () async throws -> URL?) async {
        var recorder: SessionRecorder?, error: Error?
        do { if let dir = try await folder() { recorder = try SessionRecorder(folder: dir) } } catch let e { error = e }
        self.recorder = recorder; openError = error
    }

    func append(_ samples: [Float], start: Int) { recorder?.append(samples, start: start) }

    /// nil = recording is off; otherwise the file or the reason there is none.
    func finish() async -> Result<Recording, Error>? {
        if let openError { return .failure(openError) }
        guard let recorder else { return nil }
        do { return .success(try await recorder.finish()) } catch { return .failure(error) }
    }

    /// Finishes and hands the outcome to `onRecording` (nil callback = nobody listens). A failure is also logged.
    func finishAndReport(to onRecording: (@Sendable (Result<Recording, Error>?) -> Void)?) async {
        defer { done.signal() }
        let result = await finish()
        if case .failure(let error) = result { print("Recording failed: \((error as NSError).domain) \((error as NSError).code)") }
        onRecording?(result)
    }

    /// Blocks until `finishAndReport` has completed, or `timeout`. False = timed out: the file stays as
    /// `.partial.m4a` (unplayable) and the stale-partial sweep removes it. For app quit, which cannot wait long.
    func waitUntilFinished(timeout: TimeInterval) -> Bool {
        guard done.wait(timeout: .now() + timeout) == .success else { return false }
        done.signal() // stays signalled for further waiters
        return true
    }
}
