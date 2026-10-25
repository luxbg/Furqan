import XCTest
@testable import Quran

/// Opt-in (loads the 624 MB model): QURAN_CAUSAL=1 QURAN_AUDIO_FILE=<16 kHz wav> streams a recording through the
/// causal streaming ASR as the live session would (20 ms blocks) and prints words + per-chunk compute.
final class CausalWhisperTests: XCTestCase {
    func testStreamFile() throws {
        let env = ProcessInfo.processInfo.environment
        try XCTSkipUnless(env["QURAN_CAUSAL"] == "1", "set QURAN_CAUSAL=1")
        let path = try XCTUnwrap(env["QURAN_AUDIO_FILE"], "set QURAN_AUDIO_FILE")
        var samples = try WAVLoader.load(url: URL(fileURLWithPath: path))
        samples += [Float](repeating: 0, count: 16_000 * 2)  // trailing silence closes the segment

        let model = CausalWhisperModel()
        let asr = CausalStreamingASR(model: model)
        var ms: [Int] = []
        var last = CausalStreamingASR.Update(committed: [], preview: [], pauseAfter: [], trailingSilence: true, chunks: 0, ms: 0)
        let step = 800
        var total = 0
        while total < samples.count {
            total = min(samples.count, total + step)
            let window = Array(samples[max(0, total - 16_000 * 30)..<total])
            let u = asr.poll(samples: window, total: total)
            if u.chunks > 0 { ms.append(u.ms) }
            last = u
        }
        let sorted = ms.sorted()
        print("[causal-test] chunks=\(ms.count) ms/chunk median=\(sorted[sorted.count / 2]) p90=\(sorted[sorted.count * 9 / 10]) max=\(sorted.last!)")
        print("[causal-test] \(RecitationTracker.transcript(words: last.committed + last.preview, pauseAfter: last.pauseAfter, limit: .max))")
        if let expected = env["QURAN_EXPECT"] {
            XCTAssertEqual((last.committed + last.preview).joined(separator: " "), expected)
        }
    }
}
