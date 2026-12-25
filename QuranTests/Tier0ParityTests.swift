import XCTest
@testable import Quran

/// Opt-in (loads the model): QURAN_E2E=1. Same word list as tier0/stream.py (Fixtures/tier0, from
/// `tier0/stream.py --backend cpp --wav`) except near handovers, with no dropped or duplicated words at joins.
final class Tier0ParityTests: XCTestCase {
    private static let fixtures = [
        ("correct", "Fixtures/audio/Al sajadah ayah 2-4 correct.m4a"),
        ("backtrack", "Fixtures/audio/Al Sajdah ayah 2-4 with backtracking correct.m4a"),
        ("repeat", "Fixtures/audio/mistakes/repeat-phrase.wav"),
    ]

    func testMatchesPythonTier0() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["QURAN_E2E"] == "1", "set QURAN_E2E=1")
        let tests = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        let model = CausalWhisperModel()!
        let shadow = CausalWhisperModel(sharing: model)!
        for (name, path) in Self.fixtures {
            let expected = try String(contentsOf: tests.appendingPathComponent("Fixtures/tier0/\(name).txt"), encoding: .utf8)
                .split(whereSeparator: \.isWhitespace).map(String.init)
            let samples = try WAVLoader.load(url: tests.appendingPathComponent(path)) + [Float](repeating: 0, count: 16_000)
            let asr = Tier0ASR(model: model, shadowModel: shadow, tuning: .tests)
            var final: [ASRWord] = []
            var tentative: [ASRWord] = []
            var joins: [Int] = []
            var window = 0
            for lo in stride(from: 0, to: samples.count, by: 1_600) {
                guard let u = asr.push(Array(samples[lo..<min(lo + 1_600, samples.count)])) else { continue }
                if u.windowID != window { joins.append(final.count); window = u.windowID }
                final += u.final
                tentative = u.tentative
                for w in u.final + u.tentative {
                    XCTAssertGreaterThanOrEqual(w.end, w.start, "\(name): \(w.text)")
                    XCTAssertGreaterThan(w.confidence, 0, "\(name): \(w.text)")
                    XCTAssertFalse(w.text.isEmpty, name)
                }
                XCTAssertLessThanOrEqual(u.final.last?.end ?? 0, u.tentative.first?.start ?? .max, name)
            }
            let words = (final + tentative).map(\.text)
            for (a, b) in zip(final, final.dropFirst()) { XCTAssertLessThanOrEqual(a.end, b.start, "\(name): times go back at \(b.text)") }
            XCTAssertGreaterThan(asr.handovers, 0, "\(name): fixture too short to test a join")

            let d = Self.diff(words, expected)
            print("[tier0-parity] \(name): \(words.count) words, \(asr.handovers) handovers, joins \(joins), diff \(d)")
            XCTAssertTrue(d.inserted.isEmpty, "\(name): duplicated \(d.inserted.map { words[$0] })")
            XCTAssertTrue(d.deleted.isEmpty, "\(name): dropped \(d.deleted.map { expected[$0] })")
            for i in d.substituted {
                XCTAssertTrue(joins.contains { abs($0 - i) <= 8 }, "\(name): word \(i) differs away from a join: \(words[i])")
            }
        }
    }

    /// A busy machine pushes seconds at once: the words must match small pushes, none dropped at a join (decoding once per
    /// push lost 2/3 of a recording this way).
    func testBigPushesDropNoWords() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["QURAN_E2E"] == "1", "set QURAN_E2E=1")
        let tests = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        let model = CausalWhisperModel()!, shadow = CausalWhisperModel(sharing: model)!
        let samples = try WAVLoader.load(url: tests.appendingPathComponent(Self.fixtures[0].1)) + [Float](repeating: 0, count: 16_000)
        let expected = try String(contentsOf: tests.appendingPathComponent("Fixtures/tier0/correct.txt"), encoding: .utf8)
            .split(whereSeparator: \.isWhitespace).map(String.init)
        let asr = Tier0ASR(model: model, shadowModel: shadow, tuning: .tests)
        var final: [String] = [], tail: [String] = [], joins: [Int] = [], window = 0
        for lo in stride(from: 0, to: samples.count, by: 48_000) {
            let all = asr.updates(Array(samples[lo..<min(lo + 48_000, samples.count)]))
            XCTAssertEqual(Set(all.map(\.windowID)).count, all.count, "one update per window, so the tracker sees every handover")
            for u in all {
                if u.windowID != window { joins.append(final.count); window = u.windowID }
                final += u.final.map(\.text)
                tail = u.tentative.map(\.text)
            }
        }
        XCTAssertGreaterThan(asr.handovers, 0, "fixture too short to test a join")
        let words = final + tail
        let d = Self.diff(words, expected)
        XCTAssertTrue(d.deleted.isEmpty && d.inserted.isEmpty, "\(d)")
        for i in d.substituted { XCTAssertTrue(joins.contains { abs($0 - i) <= 8 }, "word \(i) differs away from a join: \(words[i])") }
    }

    /// iPhone tuning. 200 ms pushes (the usual phone pace): the next window's catch-up never bunches up. 400 ms pushes (a phone at its
    /// limit, catch-up waits and may end in the hard cut): still no word lost.
    func testPhoneCatchUpIsSpreadOut() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["QURAN_E2E"] == "1", "set QURAN_E2E=1")
        let tests = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        let model = CausalWhisperModel()!, shadow = CausalWhisperModel(sharing: model)!
        for (name, path) in Self.fixtures { for size in [3_200, 6_400] {
            let samples = try WAVLoader.load(url: tests.appendingPathComponent(path)) + [Float](repeating: 0, count: 16_000)
            let expected = try String(contentsOf: tests.appendingPathComponent("Fixtures/tier0/\(name).txt"), encoding: .utf8)
                .split(whereSeparator: \.isWhitespace).map(String.init)
            let asr = Tier0ASR(model: model, shadowModel: shadow, tuning: .phone)
            asr.noiseSource = SplitMix64(state: 42)
            var words: [String] = [], tail: [String] = [], most = 0
            for lo in stride(from: 0, to: samples.count, by: size) {
                let before = asr.stats.shadowBlocks, forced = asr.stats.forced
                for u in asr.updates(Array(samples[lo..<min(lo + size, samples.count)])) { words += u.final.map(\.text); tail = u.tentative.map(\.text) }
                if asr.stats.forced == forced { most = max(most, asr.stats.shadowBlocks - before) }  // a hard cut catches up at once
            }
            print("[tier0-phone] \(name) \(size): handovers \(asr.handovers) rejects \(asr.stats.rejects) forced \(asr.stats.forced) most \(most)")
            XCTAssertGreaterThan(asr.handovers, 0, name)
            if size == 3_200 {
                XCTAssertLessThanOrEqual(asr.stats.forced, asr.stats.rejects, "\(name): a hard cut with no rejected spot, catch-up too slow")
                XCTAssertLessThanOrEqual(most, 2, "\(name): shadow blocks in one push")
            }
            let d = Self.diff(words + tail, expected)
            XCTAssertTrue(d.inserted.isEmpty && d.deleted.isEmpty, "\(name), \(size) per push: \(d)")
        } }
    }

    /// Levenshtein alignment: indices in `a` substituted/inserted, indices in `b` deleted.
    static func diff(_ a: [String], _ b: [String]) -> (substituted: [Int], inserted: [Int], deleted: [Int]) {
        var d = [[Int]](repeating: [Int](repeating: 0, count: b.count + 1), count: a.count + 1)
        for i in 0...a.count { d[i][0] = i }
        for j in 0...b.count { d[0][j] = j }
        for i in stride(from: 1, through: a.count, by: 1) {
            for j in stride(from: 1, through: b.count, by: 1) {
                d[i][j] = min(d[i - 1][j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1), d[i - 1][j] + 1, d[i][j - 1] + 1)
            }
        }
        var out: (substituted: [Int], inserted: [Int], deleted: [Int]) = ([], [], [])
        var i = a.count, j = b.count
        while i > 0 || j > 0 {
            if i > 0, j > 0, d[i][j] == d[i - 1][j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1) {
                if a[i - 1] != b[j - 1] { out.substituted.append(i - 1) }
                i -= 1; j -= 1
            } else if i > 0, d[i][j] == d[i - 1][j] + 1 {
                out.inserted.append(i - 1); i -= 1
            } else {
                out.deleted.append(j - 1); j -= 1
            }
        }
        return out
    }
}
