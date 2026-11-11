import XCTest
@testable import Quran

/// Opt-in. Pushes a recording through the real pipeline headless, chunked like the session, and prints the result.
/// xcodebuild only forwards env vars with the TEST_RUNNER_ prefix:
///   TEST_RUNNER_QURAN_REPLAY_FILE=<audio> TEST_RUNNER_QURAN_LOG=1 [TEST_RUNNER_QURAN_LOG_FILE=<path>] xcodebuild test -only-testing:QuranTests/ReplayTests ...
final class ReplayTests: XCTestCase {
    func testReplayFile() throws {
        let path = ProcessInfo.processInfo.environment["QURAN_REPLAY_FILE"] ?? ""
        try XCTSkipIf(path.isEmpty, "set QURAN_REPLAY_FILE")
        guard FileManager.default.fileExists(atPath: path) else { return XCTFail("QURAN_REPLAY_FILE does not exist: \(path)") }
        let samples = try WAVLoader.load(url: URL(fileURLWithPath: path)) + [Float](repeating: 0, count: 16_000)
        let database = QuranDatabase()
        let reference = TrackerReference(database: database)
        let asr = Tier0ASR(model: CausalWhisperModel()!, shadowModel: CausalWhisperModel()!)
        var detector = SilenceDetector(config: .live)
        var config = TrackerConfig.live
        config.strictness = ProcessInfo.processInfo.environment["QURAN_STRICTNESS"].flatMap(StrictnessLevel.init(rawValue:)) ?? .strict
        var tracker = RecitationTracker(reference: reference, config: config)
        var events: [RecordedEvent] = []
        for lo in stride(from: 0, to: samples.count, by: 1_600) {
            let chunk = Array(samples[lo..<min(lo + 1_600, samples.count)])
            for event in detector.process(chunk, start: lo) { tracker.silence(event); events.append(.silence(event)) }
            if let update = asr.push(chunk) { tracker.asr(update); events.append(.asr(update)) }
            tracker.clock(lo + chunk.count)
            events.append(.clock(lo + chunk.count))
        }
        tracker.end()
        events.append(.end)
        if let out = ProcessInfo.processInfo.environment["QURAN_EVENTS_OUT"] { try JSONEncoder().encode(events).write(to: URL(fileURLWithPath: out)) }
        let s = tracker.snapshot
        let name = { (f: Int) in reference.words[f].plain }
        print("[replay] bound \(s.bound.map(name) ?? "-") (\(s.bound ?? -1)) cursor \(s.committed.cursor) revealed \(s.committed.revealed.sorted().map(name))")
        XCTAssertNotNil(s.bound, "tracker never locked on: nothing recognisable in \(path)")
        XCTAssertFalse(s.committed.revealed.isEmpty, "no word was revealed")
        print("[replay] mistakes \(s.committed.mistakeWords.sorted().map(name))")
    }

    /// Replays an event stream written by `QURAN_EVENTS_OUT` through the tracker, with no model: the same ASR output under any
    /// tracker build or strictness. Prints a digest of every snapshot, so two builds can be compared.
    ///   TEST_RUNNER_QURAN_EVENTS_FILE=<json> [TEST_RUNNER_QURAN_STRICTNESS=standard] xcodebuild test -only-testing:QuranTests/ReplayTests/testReplayEvents
    func testReplayEvents() throws {
        let path = ProcessInfo.processInfo.environment["QURAN_EVENTS_FILE"] ?? ""
        try XCTSkipIf(path.isEmpty, "set QURAN_EVENTS_FILE")
        let events = try JSONDecoder().decode([RecordedEvent].self, from: Data(contentsOf: URL(fileURLWithPath: path)))
        var config = TrackerConfig.live
        config.strictness = ProcessInfo.processInfo.environment["QURAN_STRICTNESS"].flatMap(StrictnessLevel.init(rawValue:)) ?? .strict
        var tracker = RecitationTracker(reference: Q.reference, config: config)
        var digest: UInt64 = 14_695_981_039_346_656_037
        for event in events {
            switch event.kind {
            case "asr": tracker.asr(ASRUpdate(windowID: event.window, windowStart: event.windowStart, final: event.final.map(\.word), tentative: event.tentative.map(\.word)))
            case "silence": tracker.silence(SilenceEvent(start: event.a, end: event.b < 0 ? nil : event.b))
            case "clock": tracker.clock(event.a)
            default: tracker.end()
            }
            for byte in Self.canonical(tracker.snapshot).utf8 { digest = (digest ^ UInt64(byte)) &* 1_099_511_628_211 }
        }
        let s = tracker.snapshot
        print("[events] digest \(String(digest, radix: 16)) cursor \(s.committed.cursor) revealed \(s.committed.revealed.count) mistakes \(s.committed.mistakeWords.sorted()) accuracy \(s.accuracy)")
    }

    private static func canonical(_ s: TrackerSnapshot) -> String {
        let st = s.statuses.sorted { $0.key < $1.key }.map { "\($0.key):\($0.value)" }.joined(separator: ",")
        let at = s.committed.attempts.map { "\($0.flat)|\($0.heard)|\($0.start)|\($0.end)" }.joined(separator: ",")
        let live = s.liveAttempts.map { "\($0.flat)|\($0.heard)" }.joined(separator: ",")
        return "\(s.phase) \(s.bound ?? -1) \(s.cursor ?? -1) \(s.currentWord ?? -1) c\(s.committed.cursor) r\(s.committed.revealed.sorted()) m\(s.committed.mistakeWords.sorted()) o\(s.committed.offsets.sorted { $0.key < $1.key }) \(st) \(at) \(live)\n"
    }
}

/// One tracker input as the replay saw it, for `QURAN_EVENTS_OUT`. Plain mirrors: the tracker's own types are not Codable.
private struct RecordedWord: Codable {
    var text: String, start: Int, end: Int, confidence: Float
    init(_ w: ASRWord) { (text, start, end, confidence) = (w.text, w.start, w.end, w.confidence) }
    var word: ASRWord { ASRWord(text: text, start: start, end: end, confidence: confidence) }
}

private struct RecordedEvent: Codable {
    var kind: String
    var window = 0, windowStart = 0, a = 0, b = 0
    var final: [RecordedWord] = [], tentative: [RecordedWord] = []

    static func asr(_ u: ASRUpdate) -> Self {
        Self(kind: "asr", window: u.windowID, windowStart: u.windowStart, final: u.final.map(RecordedWord.init), tentative: u.tentative.map(RecordedWord.init))
    }
    static func silence(_ e: SilenceEvent) -> Self { Self(kind: "silence", a: e.start, b: e.end ?? -1) }
    static func clock(_ n: Sample) -> Self { Self(kind: "clock", a: n) }
    static let end = Self(kind: "end")
}
