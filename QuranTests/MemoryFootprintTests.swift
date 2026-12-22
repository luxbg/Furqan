import XCTest
@testable import Quran

/// Opt-in (loads the model): QURAN_E2E=1 or QURAN_MEM=<output file>. Loads the models the way the app does, streams the
/// Tier0 parity fixtures with seeded lead-in noise and prints the process footprint. Every update (text, times, confidence)
/// must equal Fixtures/tier0/seeded-stream.txt byte for byte: a memory change must not touch recognition. QURAN_MEM also
/// writes the stream to that file. The golden file comes from main on an M3 Pro (Metal); another GPU may round differently.
/// With QURAN_COREML=<folder> (the iPhone's encoder) or QURAN_MEM_AUDIO=<file> (one long recording, so both windows run
/// at once) there is no golden file: diff two QURAN_MEM outputs. QURAN_MODEL=<file> loads another model file (mapped layout).
final class MemoryFootprintTests: XCTestCase {
    func testFootprintAndOutput() throws {
        let env = ProcessInfo.processInfo.environment
        try XCTSkipUnless(env["QURAN_E2E"] == "1" || env["QURAN_MEM"] != nil, "set QURAN_E2E=1 or QURAN_MEM=<file>")
        let tests = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        let base = Self.footprintMB()
        _ = RecitationResources.database()
        let withDatabase = Self.footprintMB()
        let t0 = Date()
        let (model, shadow) = try XCTUnwrap(RecitationResources.acquireModels())
        let loadSeconds = Date().timeIntervalSince(t0)
        let loaded = Self.footprintMB()
        var peak = loaded
        var out = ""
        let long = env["QURAN_MEM_AUDIO"]
        let paths = long.map { [$0] } ?? ["Fixtures/audio/Al sajadah ayah 2-4 correct.m4a", "Fixtures/audio/Al Sajdah ayah 2-4 with backtracking correct.m4a",
                                          "Fixtures/audio/mistakes/repeat-phrase.wav"]
        for path in paths {
            let samples = try WAVLoader.load(url: URL(fileURLWithPath: path, relativeTo: tests)) + [Float](repeating: 0, count: 16_000)
            let asr = Tier0ASR(model: model, shadowModel: shadow)
            asr.noiseSource = SplitMix64(state: 42)
            out += "# \(path)\n"
            for lo in stride(from: 0, to: samples.count, by: 1_600) {
                guard let u = asr.push(Array(samples[lo..<min(lo + 1_600, samples.count)])) else { continue }
                peak = max(peak, Self.footprintMB())
                out += "w\(u.windowID) F " + u.final.map { "\($0.text)@\($0.start)-\($0.end):\($0.confidence)" }.joined(separator: " ")
                out += " T " + u.tentative.map { "\($0.text)@\($0.start)-\($0.end):\($0.confidence)" }.joined(separator: " ") + "\n"
            }
        }
        if let outPath = env["QURAN_MEM"] { try out.write(toFile: outPath, atomically: true, encoding: .utf8) }
        if long == nil, env["QURAN_COREML"] == nil {
            let golden = try String(contentsOf: tests.appendingPathComponent("Fixtures/tier0/seeded-stream.txt"), encoding: .utf8)
            XCTAssertTrue(out == golden, "ASR output differs from the golden seeded stream (diff with QURAN_MEM=<file>)")
        }
        if let hold = env["QURAN_MEM_HOLD"].flatMap(Double.init) {  // time to run `footprint` on this process
            print("[mem] holding pid \(getpid())"); fflush(stdout)
            Thread.sleep(forTimeInterval: hold)
        }
        RecitationResources.releaseModels()
        print(String(format: "[mem] base %.0f MB, database %.0f MB, models loaded %.0f MB (%.1f s), peak while decoding %.0f MB, released %.0f MB",
                     base, withDatabase, loaded, loadSeconds, peak, Self.footprintMB()))
    }

    /// phys_footprint, what Activity Monitor and jetsam count (includes Metal buffers).
    static func footprintMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return kr == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : -1
    }
}

/// Seeded generator for repeatable lead-in noise.
struct SplitMix64: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
