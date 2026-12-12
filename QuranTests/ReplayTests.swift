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
        let model = CausalWhisperModel()!
        let asr = Tier0ASR(model: model, shadowModel: CausalWhisperModel(sharing: model)!)
        asr.noiseSource = SplitMix64(state: 42)  // two runs differ only by what changed between them
        var detector = SilenceDetector(config: .live)
        var config = TrackerConfig.live
        config.strictness = ProcessInfo.processInfo.environment["QURAN_STRICTNESS"].flatMap(StrictnessLevel.init(rawValue:)) ?? .strict
        var tracker = RecitationTracker(reference: reference, config: config)
        // like the session: re-check doubtful words against the words around the cursor (QURAN_RECHECK=0 = off, for A/B)
        let env = ProcessInfo.processInfo.environment
        if let m = env["QURAN_RECHECK_MARGIN"].flatMap(Float.init) { Tier0ASR.recheckMargin = m }
        if env["QURAN_RECHECK"] != "0" { asr.expected = { RecitationSession.expected(around: tracker.snapshot.cursor, in: reference) } }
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
        let level = ProcessInfo.processInfo.environment["QURAN_STRICTNESS"].flatMap(StrictnessLevel.init(rawValue:)) ?? .strict
        let (digest, s) = try Self.replay(URL(fileURLWithPath: path), level)
        print("[events] digest \(String(digest, radix: 16)) cursor \(s.committed.cursor) revealed \(s.committed.revealed.count) mistakes \(s.committed.mistakeWords.sorted()) accuracy \(s.accuracy)")
    }

    /// Strict must stay exactly what it was (#43): the digests below are the strict tracker's output on the owner's own
    /// recordings, captured as event streams (`QURAN_EVENTS_OUT`) in `~/Library/Caches/Furqan-replay-events/<session>.json`. Neither
    /// recordings nor streams are in the repo, so this skips on any machine without them. If a strict change is meant to alter a
    /// digest, regenerate it with `testReplayEvents` and say why in the commit.
    func testStrictDigestsOnRecordedEvents() throws {
        let dir = ProcessInfo.processInfo.environment["QURAN_EVENTS_DIR"].map { URL(fileURLWithPath: $0) }
            ?? URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true).appendingPathComponent("Library/Caches/Furqan-replay-events")
        var checked = 0
        for (id, golden) in Self.strictDigests.sorted(by: { $0.key < $1.key }) {
            let file = dir.appendingPathComponent("session-\(id).json")
            guard FileManager.default.fileExists(atPath: file.path) else { continue }
            XCTAssertEqual(String(try Self.replay(file, .strict).digest, radix: 16), golden, "strict output changed on session-\(id)")
            checked += 1
        }
        try XCTSkipIf(checked == 0, "no recorded event streams in \(dir.path)")
    }

    private static let strictDigests = [
        "22D78CC4-36BC-4C4C-9982-E27F1BC08A17": "13e0aed1f1ee085a",
        "40FF1EDF-6F86-4D24-80F0-961E47AF9786": "a6081aea9845a9bc",
        "629BE26F-A96B-4FE7-98DE-D387DD74BFE6": "bfadff899ee57a50",
        "64D1E09F-9FF9-4C22-A9D7-924BAE67E1E5": "b034f2ac4992528f",
        "819A2C49-FED2-4947-A381-DE39E872C8D8": "ca5f8e8cb0552449",
        "84EE92EE-59C3-41ED-9C6F-8FCC1331F43A": "31ec481e3f9e018b",
        "949564DB-4F5E-4406-8B22-0C40F026BAC6": "d452f3702b5db049",
        "BB1D8AF3-E07A-4203-BE87-F4061E1BA125": "a69f96d00e7bc175",
        "C0FFA7F8-75D2-4497-9C28-A4585F79D394": "fbb2e715d6c7ade4",
        "CAED8621-86C6-4B97-B88F-480F82DD1DD3": "45ffa65c86a4f7ed",
        "F1B8401E-7C68-4A77-8AE4-2F1436D16C32": "3f7f95116dd4627a",
        "F59129EE-6585-4416-89F9-AC70A0ADBC59": "adfe6817bb04c25c",
    ]

    private static func replay(_ file: URL, _ level: StrictnessLevel) throws -> (digest: UInt64, snapshot: TrackerSnapshot) {
        let events = try JSONDecoder().decode([RecordedEvent].self, from: Data(contentsOf: file))
        var config = TrackerConfig.live
        config.strictness = level
        var tracker = RecitationTracker(reference: Q.reference, config: config)
        var digest: UInt64 = 14_695_981_039_346_656_037
        for event in events {
            switch event.kind {
            case "asr": tracker.asr(ASRUpdate(windowID: event.window, windowStart: event.windowStart, final: event.final.map(\.word), tentative: event.tentative.map(\.word)))
            case "silence": tracker.silence(SilenceEvent(start: event.a, end: event.b < 0 ? nil : event.b))
            case "clock": tracker.clock(event.a)
            default: tracker.end()
            }
            for byte in canonical(tracker.snapshot).utf8 { digest = (digest ^ UInt64(byte)) &* 1_099_511_628_211 }
        }
        return (digest, tracker.snapshot)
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
