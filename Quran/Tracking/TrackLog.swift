import Foundation

/// DEBUG-only trace of ASR hypotheses and tracker decisions. QURAN_LOG=1 turns it on (stdout), QURAN_LOG_FILE=<path>
/// appends to a file instead. Compiled out of release builds; never changes behaviour.
nonisolated enum TrackLog {
    #if DEBUG
    private static let env = ProcessInfo.processInfo.environment
    static let enabled = env["QURAN_LOG"] == "1" || env["QURAN_LOG_FILE"] != nil
    private static let lock = NSLock()
    private static let file: FileHandle? = {
        guard let path = env["QURAN_LOG_FILE"] else { return nil }
        if !FileManager.default.fileExists(atPath: path) { FileManager.default.createFile(atPath: path, contents: nil) }
        let handle = FileHandle(forWritingAtPath: path)
        _ = try? handle?.seekToEnd()
        return handle
    }()

    static func log(_ line: @autoclosure () -> String) {
        guard enabled else { return }
        let text = line()
        lock.lock()
        defer { lock.unlock() }
        if let file { file.write(Data((text + "\n").utf8)) } else { print(text) }
    }
    #else
    static var enabled: Bool { false }
    @inline(__always) static func log(_ line: @autoclosure () -> String) {}
    #endif

    static func seconds(_ sample: Sample) -> String { String(format: "%.2f", Double(sample) / 16_000) }
    static func words(_ words: [ASRWord]) -> String {
        words.map { "\($0.text)@\(seconds($0.start))-\(seconds($0.end)) c\(String(format: "%.2f", $0.confidence))" }.joined(separator: " | ")
    }
}
