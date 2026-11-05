import Foundation

#if DEBUG
/// DEBUG-only trace of ASR hypotheses and tracker decisions. QURAN_LOG=1 turns it on (stdout), QURAN_LOG_FILE=<path>
/// appends to a file instead (created 0600). The trace contains the recited text: treat it as private.
/// Compiled out of release builds (the release `TrackLog` below is empty); never changes behaviour.
nonisolated enum TrackLog {
    private static let env = ProcessInfo.processInfo.environment
    static let enabled = env["QURAN_LOG"] == "1" || env["QURAN_LOG_FILE"] != nil
    private static let lock = NSLock()
    private static let file: FileHandle? = {
        guard let path = env["QURAN_LOG_FILE"] else { return nil }
        if !FileManager.default.fileExists(atPath: path) {
            FileManager.default.createFile(atPath: path, contents: nil, attributes: [.posixPermissions: 0o600])
        }
        guard let handle = FileHandle(forWritingAtPath: path) else {
            print("[log] cannot open QURAN_LOG_FILE \(path); logging to stdout")
            return nil
        }
        _ = try? handle.seekToEnd()
        return handle  // kept open for the process lifetime
    }()

    static func log(_ line: @autoclosure () -> String) {
        guard enabled else { return }
        let text = line()
        lock.lock()
        defer { lock.unlock() }
        if let file { file.write(Data((text + "\n").utf8)) } else { print(text) }
    }

    static func seconds(_ sample: Sample) -> String { String(format: "%.2f", Double(sample) / SessionRecorder.sampleRate) }
    static func words(_ words: [ASRWord]) -> String {
        words.map { "\($0.text)@\(seconds($0.start))-\(seconds($0.end)) c\(String(format: "%.2f", $0.confidence))" }.joined(separator: " | ")
    }
}
#else
nonisolated enum TrackLog {
    static var enabled: Bool { false }
    @inline(__always) static func log(_ line: @autoclosure () -> String) {}
    @inline(__always) static func seconds(_ sample: Sample) -> String { "" }
    @inline(__always) static func words(_ words: [ASRWord]) -> String { "" }
}
#endif
