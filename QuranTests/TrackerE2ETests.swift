import XCTest
@testable import Quran

/// Opt-in (loads the model): QURAN_E2E=1. Real audio through SilenceDetector + Tier0ASR + RecitationTracker, fed
/// in chunks as the session does.
final class TrackerE2ETests: XCTestCase {
    private static let database = QuranDatabase()
    private static let reference = TrackerReference(database: database)
    private static let audio = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/audio")

    private func flat(_ surah: Int, _ ayah: Int, _ word: Int = 1) -> Int {
        let db = Self.database
        return db.flatStart(ofAyahIndex: db.ayahs.firstIndex { $0.surah == surah && $0.ayahNumber == ayah }!) + word - 1
    }

    private func run(_ name: String, model: CausalWhisperModel, shadow: CausalWhisperModel, config: TrackerConfig = .live) throws -> TrackerSnapshot {
        let samples = try WAVLoader.load(url: Self.audio.appendingPathComponent(name)) + [Float](repeating: 0, count: 16_000)
        let asr = Tier0ASR(model: model, shadowModel: shadow, tuning: .tests)
        var detector = SilenceDetector(config: config)
        var tracker = RecitationTracker(reference: Self.reference, config: config)
        if ProcessInfo.processInfo.environment["QURAN_RECHECK"] != "0" {
            asr.expected = { RecitationSession.expected(around: tracker.snapshot.cursor, in: Self.reference) }
        }
        var redFlashes = Set<Int>()
        var quiet = false
        for lo in stride(from: 0, to: samples.count, by: 1_600) {
            let chunk = Array(samples[lo..<min(lo + 1_600, samples.count)])
            for event in detector.process(chunk, start: lo) { tracker.silence(event); quiet = event.end == nil }
            let update = asr.push(chunk, quiet: quiet)
            if let update { tracker.asr(update) }
            tracker.clock(lo + chunk.count)
            for (flat, status) in tracker.snapshot.statuses where status == .mistakeLive && redFlashes.insert(flat).inserted {
                print("[e2e]   flash on «\(Self.reference.words[flat].plain)» tail \((update?.tentative ?? []).map(\.text))")
            }
        }
        tracker.end()
        let s = tracker.snapshot
        let text = { (f: Int) in Self.reference.words[f].plain }
        print("[e2e] \(name): bound \(s.bound.map(text) ?? "-") cursor \(s.committed.cursor) revealed \(s.committed.revealed.count) accuracy \(String(format: "%.2f", s.accuracy)) handovers \(asr.handovers)")
        for f in s.committed.mistakeWords.sorted() { print("[e2e]   mistake \(f) «\(text(f))»") }
        for a in s.committed.attempts.prefix(40) { print("[e2e]   attempt \(a.flat) «\(text(a.flat))» heard «\(a.heard)» at \(Double(a.start) / 16_000)s") }
        let flashes = redFlashes.subtracting(s.committed.mistakeWords).sorted()
        if !flashes.isEmpty { print("[e2e]   red flashes that vanished: \(flashes.map(text))") }
        return s
    }

    /// The real session loop, stop included, from a file played fast.
    @MainActor
    func testSessionWiring() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["QURAN_E2E"] == "1", "set QURAN_E2E=1")
        let bar = RecitationBarState()
        let name = "Al Sajdah ayah 2-4 with backtracking correct.m4a"
        let session = RecitationSession(audio: try FileAudioSource(url: Self.audio.appendingPathComponent(name), speed: 3), barState: bar, recordingFolder: { nil })
        session.start()
        var cursors: Set<Int> = []
        let started = Date()
        while Date().timeIntervalSince(started) < 60 + 20 {  // 60 s of audio at 3x, plus model load
            try await Task.sleep(nanoseconds: 200_000_000)
            if let cursor = bar.tracking?.cursor { cursors.insert(cursor) }
            if cursors.contains(flat(32, 5)) { break }
        }
        session.stop()
        while bar.tracking?.phase != .finished, Date().timeIntervalSince(started) < 100 {
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        let s = try XCTUnwrap(bar.tracking)
        print("[e2e] session: \(s.phase) cursor \(s.committed.cursor) stats \(String(describing: bar.stats)) transcript \(bar.liveTranscript)")
        XCTAssertEqual(s.phase, .finished)
        XCTAssertEqual(s.bound, flat(32, 2))
        XCTAssertEqual(s.committed.revealed, Set(flat(32, 2)..<flat(32, 5)))
        XCTAssertEqual(s.mistakeCount, 0)
        let stats = try XCTUnwrap(bar.stats)
        XCTAssertEqual(stats.percent, 100)
        XCTAssertEqual(stats.mistakes, 0)
        XCTAssertGreaterThan(cursors.count, 5, "published as it went")

        // Starting again on the same bar and model: locating, not the old result.
        let again = RecitationSession(audio: try FileAudioSource(url: Self.audio.appendingPathComponent(name), speed: 3), barState: bar, recordingFolder: { nil })
        again.start()
        while bar.tracking?.phase == .finished, Date().timeIntervalSince(started) < 120 {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertEqual(bar.tracking?.phase, .locating)
        while bar.tracking?.phase != .tracking, Date().timeIntervalSince(started) < 140 {
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        XCTAssertEqual(bar.tracking?.bound, flat(32, 2))
        again.stop()
        while bar.tracking?.phase != .finished, Date().timeIntervalSince(started) < 160 {
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        XCTAssertEqual(bar.tracking?.phase, .finished)
    }

    /// What the model invents on room noise and silence, against its confidence on real words: picks `minWordConfidence`.
    func testConfidenceOnNoiseVersusSpeech() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["QURAN_E2E"] == "1", "set QURAN_E2E=1")
        let model = CausalWhisperModel()!, shadow = CausalWhisperModel(sharing: model)!
        func words(_ samples: [Float]) -> [ASRWord] {
            let asr = Tier0ASR(model: model, shadowModel: shadow, tuning: .tests)
            var final: [ASRWord] = [], tentative: [ASRWord] = []
            for lo in stride(from: 0, to: samples.count, by: 1_600) {
                guard let u = asr.push(Array(samples[lo..<min(lo + 1_600, samples.count)])) else { continue }
                final += u.final
                tentative = u.tentative
            }
            return final + tentative
        }
        var noise: [String: [Float]] = ["zero": [Float](repeating: 0, count: 12 * 16_000)]
        for db: Float in [-70, -50, -35, -20, -10] {
            let rms = pow(10, db / 20)
            noise["\(db) dB"] = (0..<12 * 16_000).map { _ in Float.random(in: -1...1) * rms * 1.73 }
        }
        for (name, samples) in noise.sorted(by: { $0.key < $1.key }) {
            let invented = words(samples)
            print("[conf] noise \(name): \(invented.map { "\($0.text) \(String(format: "%.2f", $0.confidence))" })")
            // Expectation on ep3: no words at all on noise. Not a threshold test; if a model ever invents words, they must
            // stay under the live cut.
            XCTAssertTrue(invented.isEmpty || invented.allSatisfy { $0.confidence < TrackerConfig.live.minWordConfidence }, name)
        }
        let speech = try WAVLoader.load(url: Self.audio.appendingPathComponent("Al Sajdah ayah 2-4 with backtracking correct.m4a"))
        let c = words(speech).map(\.confidence).sorted()
        print("[conf] speech: n \(c.count) min \(c[0]) p5 \(c[c.count / 20]) median \(c[c.count / 2])")
        XCTAssertGreaterThan(c[0], TrackerConfig.live.minWordConfidence)
    }

    func testFixtures() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["QURAN_E2E"] == "1", "set QURAN_E2E=1")
        let model = CausalWhisperModel()!, shadow = CausalWhisperModel(sharing: model)!
        let range = flat(32, 2)..<flat(32, 5)

        // Hard: correct recitations reveal every word. The first has a listed model error (32:3 word 3 heard افْسَرَاهُ,
        // also on ep2), forgiven here so the rest of the fixture still counts.
        var forgiving = TrackerConfig.live
        forgiving.whitelist = [LetterConfusion(a: "\u{062A}", b: "\u{0633}")]
        let correct = try run("Al sajadah ayah 2-4 correct.m4a", model: model, shadow: shadow, config: forgiving)
        XCTAssertEqual(correct.bound, flat(32, 2))
        XCTAssertEqual(correct.committed.revealed, Set(range), "missing \(Set(range).subtracting(correct.committed.revealed).sorted())")
        XCTAssertEqual(correct.committed.mistakeWords, [])
        let backtrack = try run("Al Sajdah ayah 2-4 with backtracking correct.m4a", model: model, shadow: shadow)
        XCTAssertEqual(backtrack.bound, flat(32, 2))
        XCTAssertEqual(backtrack.committed.revealed, Set(range), "missing \(Set(range).subtracting(backtrack.committed.revealed).sorted())")
        XCTAssertEqual(backtrack.committed.mistakeWords, [])

        // Hard: labelled mistakes. The cursor waits at the first wrong word.
        let labels = try JSONDecoder().decode([String: [String: Value]].self, from: Data(contentsOf: Self.audio.appendingPathComponent("mistakes/mistakes.json")))
        let start = flat(37, 1)
        for name in ["skip-word", "swap-word", "wrong-harakah"] {
            let s = try run("mistakes/\(name).wav", model: model, shadow: shadow)
            let spoken = labels[name]?["spoken"]?.words ?? [], quran = labels[name]?["quran"]?.words ?? []
            let k = try XCTUnwrap(zip(spoken, quran).enumerated().first { $0.element.0 != $0.element.1 }?.offset, name)
            XCTAssertEqual(s.bound, start, name)
            // Within a word: the model can tidy the wrong word (كُلَّ heard كُلِّ) and garble its neighbour instead.
            XCTAssertEqual(s.committed.mistakeWords.count, 1, name)
            XCTAssertLessThanOrEqual(abs(s.committed.cursor - (start + k)), 1, "\(name): stops at the first wrong word")
            XCTAssertEqual(s.committed.mistakeWords, [s.committed.cursor], name)
        }
        let repeated = try run("mistakes/repeat-phrase.wav", model: model, shadow: shadow)
        XCTAssertEqual(repeated.bound, start)
        XCTAssertEqual(repeated.committed.mistakeWords, [], "repeat-phrase")
        XCTAssertEqual(repeated.committed.revealed.count, 27, "repeat-phrase")

        let anam = try run("الانعام ٤-٥.m4a", model: model, shadow: shadow)
        XCTAssertEqual(anam.bound, flat(6, 4), "a growing tail word must not lock elsewhere")

        // Report only: no trustworthy labels.
        for name in ["surah 41 ayah4 45 with mistake + backtrack in ayah 47.m4a", "Al Sajdah ayah 2-4 one word wrong tashkeel.m4a",
                     "Al sajdah ayah 2-4 with backtracking wrong words and tashkeel.m4a", "الصافات ١-٧.m4a"] {
            _ = try run(name, model: model, shadow: shadow)
        }
    }

    private enum Value: Decodable {
        case words([String]), number(Double)
        init(from decoder: Decoder) throws {
            let c = try decoder.singleValueContainer()
            if let w = try? c.decode([String].self) { self = .words(w) } else { self = .number(try c.decode(Double.self)) }
        }
        var words: [String]? { if case let .words(w) = self { return w } else { return nil } }
    }
}
