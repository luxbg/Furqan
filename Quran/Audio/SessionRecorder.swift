import AVFoundation

nonisolated struct RecordingError: Error { let message: String }

/// The recordings folder (`Application Support/<bundle>/Recordings`, 0700) and the only place audio paths are resolved.
/// `SessionRecord.audioPath` holds a file name inside it, never an absolute path.
nonisolated enum RecordingStore {
    /// `base` replaces Application Support (tests).
    static func folder(base: URL? = nil) throws -> URL {
        let base = try base ?? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        let dir = base.appendingPathComponent(Bundle.main.bundleIdentifier ?? "Furqan", isDirectory: true)
            .appendingPathComponent("Recordings", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path) // dir may predate this build
        return dir
    }

    /// Resolves a stored `audioPath` to a file directly inside `folder`. Throws for anything else (separators, `..`,
    /// absolute paths, a symlink leading out). Every delete or read of a recording must go through this.
    static func resolve(_ audioPath: String, in folder: URL) throws -> URL {
        guard !audioPath.isEmpty, audioPath != ".", audioPath != "..", !audioPath.contains("/"), !audioPath.contains("\0") else {
            throw RecordingError(message: "audio path \(audioPath.debugDescription) is not a file name")
        }
        let dir = folder.resolvingSymlinksInPath()
        let url = dir.appendingPathComponent(audioPath)
        guard url.resolvingSymlinksInPath().deletingLastPathComponent().path == dir.path else {
            throw RecordingError(message: "audio path \(audioPath.debugDescription) leaves the recordings folder")
        }
        return url
    }

    /// Deletes a recording by its stored path. A missing file is not an error (already gone).
    static func delete(_ audioPath: String, in folder: URL) throws {
        let url = try resolve(audioPath, in: folder)
        do { try FileManager.default.removeItem(at: url) } catch CocoaError.fileNoSuchFile {}
    }

    /// Deletes recordings last modified more than `days` ago and returns their names, so the caller can clear the
    /// matching `audio_path` rows (`SessionStore.clearAudioPath`). Retention hook for #46; nothing calls it yet.
    @discardableResult
    static func purge(olderThanDays days: Int, in folder: URL, now: Date = Date()) throws -> [String] {
        guard days > 0 else { throw RecordingError(message: "days \(days) must be > 0") }
        let cutoff = now.addingTimeInterval(-Double(days) * 86_400)
        var removed: [String] = []
        for url in try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])
        where url.pathExtension == "m4a" {
            guard let modified = try url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate, modified < cutoff else { continue }
            try delete(url.lastPathComponent, in: folder)
            removed.append(url.lastPathComponent)
        }
        return removed
    }
}

nonisolated struct Recording: Equatable {
    /// File name inside the recordings folder; store as `SessionRecord.audioPath`.
    var audioPath: String
    var seconds: Double
}

/// Writes a session's 16 kHz mono samples to a compressed m4a (AAC) on its own serial queue, so encoding and disk
/// I/O never run on the audio thread or the recognition loop. `append` only copies and enqueues.
/// Errors are kept (first one wins) and thrown by `finish`; after an error further audio is dropped, never silently.
nonisolated final class SessionRecorder: @unchecked Sendable { // all mutable state is confined to `queue`
    static let sampleRate = 16_000.0
    private static let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 1, interleaved: false)!

    private let queue = DispatchQueue(label: "SessionRecorder.write", qos: .utility)
    private let url: URL
    private let name: String
    private var file: AVAudioFile?
    private var written = 0
    private var failure: Error?

    init(folder: URL) throws {
        name = "session-\(UUID().uuidString).m4a"
        url = folder.appendingPathComponent(name)
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: Self.sampleRate,
                                       AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 32_000]
        file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        do { try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path) }
        catch { try? FileManager.default.removeItem(at: url); throw error }
    }

    /// `start` is the sample index of `samples[0]` in the session. A jump forward (the capture window overflowed)
    /// is filled with silence so the file keeps the session's real duration.
    func append(_ samples: [Float], start: Int) {
        queue.async { [self] in
            guard failure == nil, let file else { return }
            do {
                guard start >= written else { throw RecordingError(message: "samples out of order: \(start) < \(written)") }
                try write(file, [Float](repeating: 0, count: start - written))
                try write(file, samples)
            } catch { failure = error }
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

    /// Flushes, closes the file and returns it; on any earlier error deletes the partial file and throws that error.
    func finish() throws -> Recording {
        try queue.sync {
            file = nil // closing finalises the m4a
            if let failure { try? FileManager.default.removeItem(at: url); throw failure }
            guard written > 0 else { try? FileManager.default.removeItem(at: url); throw RecordingError(message: "nothing recorded") }
            return Recording(audioPath: name, seconds: Double(written) / Self.sampleRate)
        }
    }

    /// Closes and deletes the file (session cancelled).
    func discard() {
        queue.sync { file = nil; try? FileManager.default.removeItem(at: url) }
    }
}
