import XCTest
@testable import Quran

/// Opt-in (loads the model): QURAN_RECORDINGS=<folder of audio> QURAN_OUT=<folder>. One word per line per file, with
/// the lead-in noise seeded, so two runs differ only by what changed between them (e.g. QURAN_COREML set or not).
final class RecordingTranscriptTests: XCTestCase {
    /// QURAN_E2E=1 + QURAN_COREML: Core ML dropped mid-window (as after a failed prediction), ggml carries on with the same words.
    func testGgmlTakesOverMidStream() throws {
        let env = ProcessInfo.processInfo.environment
        try XCTSkipUnless(env["QURAN_E2E"] == "1" && env["QURAN_COREML"] != nil, "set QURAN_E2E=1 and QURAN_COREML")
        let tests = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        let samples = try WAVLoader.load(url: tests.appendingPathComponent("Fixtures/audio/Al sajadah ayah 2-4 correct.m4a")) + [Float](repeating: 0, count: 16_000)
        let expected = try String(contentsOf: tests.appendingPathComponent("Fixtures/tier0/correct.txt"), encoding: .utf8)
            .split(whereSeparator: \.isWhitespace).map(String.init)
        let model = CausalWhisperModel()!, shadow = CausalWhisperModel(sharing: model)!
        let asr = Tier0ASR(model: model, shadowModel: shadow, tuning: .tests)
        XCTAssertTrue(asr.usesCoreML)
        var final: [String] = [], tail: [String] = []
        for lo in stride(from: 0, to: samples.count, by: 4_800) {
            if lo == 27 * 4_800 { model.dropCoreML(); shadow.dropCoreML() }
            if let u = asr.push(Array(samples[lo..<min(lo + 4_800, samples.count)])) { final += u.final.map(\.text); tail = u.tentative.map(\.text) }
        }
        XCTAssertFalse(asr.usesCoreML)
        let d = Tier0ParityTests.diff(final + tail, expected)
        XCTAssertTrue(d.inserted.isEmpty && d.deleted.isEmpty, "\(d)")
    }

    func testTranscribeFolder() throws {
        let env = ProcessInfo.processInfo.environment
        guard let folder = env["QURAN_RECORDINGS"], let out = env["QURAN_OUT"] else { throw XCTSkip("set QURAN_RECORDINGS and QURAN_OUT") }
        let model = CausalWhisperModel()!, shadow = CausalWhisperModel(sharing: model)!
        XCTAssertEqual(model.coreML != nil, env["QURAN_COREML"] != nil, "Core ML asked for and not loaded")
        let files = try FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: folder), includingPropertiesForKeys: nil)
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        for file in files where ["m4a", "wav"].contains(file.pathExtension) {
            let samples = try WAVLoader.load(url: file) + [Float](repeating: 0, count: 16_000)
            let asr = Tier0ASR(model: model, shadowModel: shadow, tuning: .tests)
            asr.noiseSource = SplitMix64(state: 42)
            var final: [String] = [], tail: [String] = []
            // QURAN_CHUNK=<samples> fixed chunks (a busy Mac pushes seconds at once); QURAN_JITTER=1: uneven chunks like the live loop (50 ms polls, up to 1.5 s when a push ran long)
            var rng = SplitMix64(state: 7), lo = 0
            while lo < samples.count {
                let n = env["QURAN_JITTER"] == "1" ? [800, 1_600, 4_800, 4_800, 6_400, 9_600, 24_000].randomElement(using: &rng)! : Int(env["QURAN_CHUNK"] ?? "") ?? 4_800
                if let u = asr.push(Array(samples[lo..<min(lo + n, samples.count)])) { final += u.final.map(\.text); tail = u.tentative.map(\.text) }
                lo += n
            }
            try (final + tail).joined(separator: "\n").write(toFile: "\(out)/\(file.deletingPathExtension().lastPathComponent).txt", atomically: true, encoding: .utf8)
            print("[transcript] \(file.lastPathComponent): \(samples.count / 16_000) s, \(final.count + tail.count) words, \(asr.handovers) handovers")
        }
    }
}
