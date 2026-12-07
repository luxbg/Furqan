import XCTest
@testable import Quran

/// Opt-in (loads the model): QURAN_RECORDINGS=<folder of audio> QURAN_OUT=<folder>. One word per line per file, with
/// the lead-in noise seeded, so two runs differ only by what changed between them (e.g. QURAN_COREML set or not).
final class RecordingTranscriptTests: XCTestCase {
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
            for lo in stride(from: 0, to: samples.count, by: 4_800) {
                if let u = asr.push(Array(samples[lo..<min(lo + 4_800, samples.count)])) { final += u.final.map(\.text); tail = u.tentative.map(\.text) }
            }
            try (final + tail).joined(separator: "\n").write(toFile: "\(out)/\(file.deletingPathExtension().lastPathComponent).txt", atomically: true, encoding: .utf8)
            print("[transcript] \(file.lastPathComponent): \(samples.count / 16_000) s, \(final.count + tail.count) words, \(asr.handovers) handovers")
        }
    }
}
