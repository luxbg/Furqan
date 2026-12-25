import XCTest
@testable import Quran

/// Opt-in (loads the model): QURAN_POWER=1. Real audio in 300 ms pushes, flat out: where the ASR time goes (same split as
/// `PowerLog`). A Mac's GPU is not the phone's: compare before/after on one machine, not against the phone.
final class PowerBenchTests: XCTestCase {
    func testWhereTheTimeGoes() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["QURAN_POWER"] == "1", "set QURAN_POWER=1")
        let tests = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        let model = CausalWhisperModel()!
        // QURAN_TUNE="shadowStart=21,keepLo=5": handover timing to try (see Tier0ASR.Tuning); QURAN_SAVE / QURAN_COMPARE: word list file.
        let tuning = Tier0ASR.Tuning.tests
        let asr = Tier0ASR(model: model, shadowModel: CausalWhisperModel(sharing: model)!, tuning: tuning)
        let names = ["surah 41 ayah4 45 with mistake + backtrack in ayah 47.m4a", "Al sajadah ayah 2-4 correct.m4a", "Al Sajdah ayah 2-4 with backtracking correct.m4a"]
        let samples = try names.flatMap { try WAVLoader.load(url: tests.appendingPathComponent("Fixtures/audio/\($0)")) }
        var ms: [Double] = []
        var final: [String] = [], tail: [String] = []
        for lo in stride(from: 0, to: samples.count, by: 4_800) {
            let t0 = DispatchTime.now().uptimeNanoseconds
            if let u = asr.push(Array(samples[lo..<min(lo + 4_800, samples.count)])) { final += u.final.map(\.text); tail = u.tentative.map(\.text) }
            ms.append(Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e6)
        }
        let s = asr.stats, n = Double(ms.count)
        func per(_ v: UInt64) -> String { String(format: "%.1f", Double(v) / 1e6 / n) }
        print("[power] \(Int(n)) chunks (\(Int(n * 0.3)) s audio), \(asr.handovers) handovers, \(final.count) final words, tuning \(tuning)")
        print("[power] ms/chunk \(String(format: "%.1f", ms.reduce(0, +) / n)) | mel \(per(s.mel)) enc \(per(s.encode)) dec \(per(s.decode)) shadow \(per(s.shadow)) | blocks \(s.blocks) shadow blocks \(s.shadowBlocks) shadow starts \(s.shadowStarts) rejects \(s.rejects) forced \(s.forced)")
        let env = ProcessInfo.processInfo.environment
        if let path = env["QURAN_SAVE"] { try (final + tail).joined(separator: " ").write(toFile: path, atomically: true, encoding: .utf8) }
        if let path = env["QURAN_COMPARE"] {
            let base = try String(contentsOfFile: path, encoding: .utf8).split(separator: " ").map(String.init)
            let d = Tier0ParityTests.diff(final + tail, base)
            print("[power] vs baseline: \(d.substituted.count) substituted, \(d.inserted.count) inserted, \(d.deleted.count) dropped of \(base.count)")
        }
    }
}

extension PowerBenchTests {
    /// A 25 s pause in the middle: with parking the ASR does no work during it and the words around it are the same.
    func testParkingKeepsTheWords() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["QURAN_POWER"] == "1", "set QURAN_POWER=1")
        let tests = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        let model = CausalWhisperModel()!, shadow = CausalWhisperModel(sharing: model)!
        let speech = try WAVLoader.load(url: tests.appendingPathComponent("Fixtures/audio/Al sajadah ayah 2-4 correct.m4a"))
        let second = try WAVLoader.load(url: tests.appendingPathComponent("Fixtures/audio/Al Sajdah ayah 2-4 with backtracking correct.m4a"))
        let room = (0..<25 * 16_000).map { _ in Float.random(in: -1...1) * 0.0006 }  // about -58 dB room
        let samples = speech + room + second + room.prefix(3 * 16_000) + speech.prefix(5 * 16_000)

        func run(_ tuning: Tier0ASR.Tuning) -> (words: [String], stats: Tier0Stats, ms: Double) {
            let asr = Tier0ASR(model: model, shadowModel: shadow, tuning: tuning)
            var detector = SilenceDetector(config: .live)
            var quiet = false, final: [String] = [], tail: [String] = [], busy = 0.0
            for lo in stride(from: 0, to: samples.count, by: 4_800) {
                let chunk = Array(samples[lo..<min(lo + 4_800, samples.count)])
                for event in detector.process(chunk, start: lo) { quiet = event.end == nil }
                let t0 = DispatchTime.now().uptimeNanoseconds
                let u = asr.push(chunk, quiet: quiet)
                busy += Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e6
                if let u { final += u.final.map(\.text); tail = u.tentative.map(\.text) }
            }
            return (final + tail, asr.stats, busy)
        }
        let plain = run(Tier0ASR.Tuning(keepWarm: false))
        let again = run(Tier0ASR.Tuning(keepWarm: false))  // the control: noise lead-ins differ run to run
        var phone = Tier0ASR.Tuning.phone
        let env = ProcessInfo.processInfo.environment
        if let v = env["QURAN_PARK"].flatMap(Int.init) { phone.parkAfter = v }
        if let v = env["QURAN_PREROLL"].flatMap(Int.init) { phone.preRoll = v }
        let parked = run(phone)
        let d = Tier0ParityTests.diff(parked.words, plain.words)
        let control = Tier0ParityTests.diff(again.words, plain.words)
        print("[power] control (no parking, rerun): \(control.substituted.count) substituted, \(control.inserted.count) inserted, \(control.deleted.count) dropped")
        for i in d.substituted { print("[power]   parked word \(i): \(parked.words[i]) | around: \(plain.words[max(0, i - 2)..<min(plain.words.count, i + 3)].joined(separator: " "))") }
        for i in d.deleted { print("[power]   dropped plain word \(i): \(plain.words[i]) | parked has \(parked.words[max(0, i - 2)..<min(parked.words.count, i + 3)].joined(separator: " "))") }
        print("[power] parking: \(plain.words.count) words vs \(parked.words.count); \(d.substituted.count) substituted, \(d.inserted.count) inserted, \(d.deleted.count) dropped; blocks \(plain.stats.blocks) -> \(parked.stats.blocks); busy ms \(Int(plain.ms)) -> \(Int(parked.ms))")
        XCTAssertLessThan(parked.stats.blocks, plain.stats.blocks - 20, "the pause was not skipped")
        XCTAssertTrue(d.inserted.isEmpty && d.deleted.isEmpty, "words added or lost around the pause: \(d)")
    }
}

extension Tier0ASR.Tuning {
    /// What the model tests run with: the Mac defaults, or the iPhone's with QURAN_PHONE=1 / eco (the same audio through the phone's settings),
    /// then any knob in QURAN_TUNE="shadowStart=21,keepLo=5,keepHi=9,hardCut=26,keepWarm=0,parkAfter=15,preRoll=8000".
    static var tests: Self {
        let env = ProcessInfo.processInfo.environment
        var tuning = env["QURAN_PHONE"] == "1" ? Self.phone : env["QURAN_PHONE"] == "eco" ? Self.ecoHandover : Self()
        for pair in (env["QURAN_TUNE"] ?? "").split(separator: ",") {
            let kv = pair.split(separator: "="), v = Int(kv[1]) ?? 0
            switch kv[0] {
            case "shadowStart": tuning.shadowStart = v
            case "keepLo": tuning.keepLo = v
            case "keepHi": tuning.keepHi = v
            case "hardCut": tuning.hardCut = v
            case "keepWarm": tuning.keepWarm = v != 0
            case "parkAfter": tuning.parkAfter = v
            case "preRoll": tuning.preRoll = v
            case "spreadCatchUp": tuning.spreadCatchUp = v != 0
            default: preconditionFailure("unknown knob \(kv[0])")
            }
        }
        return tuning
    }
}
