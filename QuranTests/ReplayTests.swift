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
        var tracker = RecitationTracker(reference: reference, config: .live)
        for lo in stride(from: 0, to: samples.count, by: 1_600) {
            let chunk = Array(samples[lo..<min(lo + 1_600, samples.count)])
            for event in detector.process(chunk, start: lo) { tracker.silence(event) }
            if let update = asr.push(chunk) { tracker.asr(update) }
            tracker.clock(lo + chunk.count)
        }
        tracker.end()
        let s = tracker.snapshot
        let name = { (f: Int) in reference.words[f].plain }
        print("[replay] bound \(s.bound.map(name) ?? "-") (\(s.bound ?? -1)) cursor \(s.committed.cursor) revealed \(s.committed.revealed.sorted().map(name))")
        XCTAssertNotNil(s.bound, "tracker never locked on: nothing recognisable in \(path)")
        XCTAssertFalse(s.committed.revealed.isEmpty, "no word was revealed")
        print("[replay] mistakes \(s.committed.mistakeWords.sorted().map(name))")
    }
}
