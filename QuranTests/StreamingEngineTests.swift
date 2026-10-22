import XCTest
@testable import Quran

/// Port of scripts/tests/test_streaming.py (scripted-decoder unit tests) plus an opt-in replay of the fixture
/// recordings through the real model (QURAN_STREAMING_REPLAY=1).
final class StreamingEngineTests: XCTestCase {
    private let sr = 16_000

    // MARK: helpers

    /// Synthetic vowel-like audio in 0.5 s bursts with 0.2 s gaps: passes the energy + voicing gate.
    private func voiced(_ seconds: Double, amp: Float = 0.1) -> [Float] {
        var rng = SystemRandomNumberGenerator()
        _ = rng
        return (0..<Int(seconds * Double(sr))).map { i in
            let t = Double(i) / Double(sr)
            guard t.truncatingRemainder(dividingBy: 0.7) < 0.5 else { return Float(sin(Double(i) * 12.9898) * 0.0005) }
            var v = 0.0
            for k in 1...5 { v += sin(2 * .pi * 120 * Double(k) * t) / Double(k) }
            return amp * Float(v)
        }
    }

    private func decode(_ text: String, p: Float = 0.99, ms: Int = 300) -> StreamingDecode {
        var toks: [StreamingToken] = []
        for w in text.split(separator: " ") {
            let first = String(w.first!), rest = String(w.dropFirst())
            toks.append(StreamingToken(bytes: Array((" " + first).utf8), p: p))
            if !rest.isEmpty { toks.append(StreamingToken(bytes: Array(rest.utf8), p: p)) }
        }
        return StreamingDecode(text: text, minP: p, ms: ms, tokens: toks)
    }

    /// Returns pass i of `passes` (the last one repeats).
    private final class Scripted: StreamingDecoder {
        var passes: [([Float]) -> StreamingDecode]
        var calls = 0
        init(_ passes: [([Float]) -> StreamingDecode]) { self.passes = passes }
        convenience init(_ d: StreamingDecode) { self.init([{ _ in d }]) }
        func decode(_ samples: [Float]) -> StreamingDecode {
            defer { calls += 1 }
            return passes[min(calls, passes.count - 1)](samples)
        }
    }

    private func drive(_ engine: StreamingEngine, _ audio: [Float], step: Double = 0.3) -> [[String]] {
        var snaps: [[String]] = []
        var pos = Int(0.5 * Double(sr))
        while pos <= audio.count {
            _ = engine.poll(samples: Array(audio[..<pos].suffix(30 * sr)), total: pos)
            snaps.append(engine.committed)
            pos += Int(step * Double(sr))
        }
        return snaps
    }

    private func assertAppendOnly(_ snaps: [[String]], file: StaticString = #filePath, line: UInt = #line) {
        for (a, b) in zip(snaps, snaps.dropFirst()) {
            XCTAssertEqual(Array(b.prefix(a.count)), a, "committed text was rewritten", file: file, line: line)
        }
    }

    // MARK: gate

    func testSilenceNeverDecodes() {
        let dec = Scripted(decode("وَالصَّافَّاتِ صَفًّا"))
        let eng = StreamingEngine(decoder: dec)
        _ = drive(eng, [Float](repeating: 0, count: 10 * sr))
        XCTAssertEqual(dec.calls, 0)
        XCTAssertTrue(eng.committed.isEmpty)
    }

    func testNoiseAndClicksNeverDecode() {
        var seed: UInt64 = 1
        let noise: [Float] = (0..<10 * sr).map { _ in
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return (Float(seed >> 40) / Float(1 << 24) - 0.5) * 0.17
        }
        let clicks: [Float] = (0..<10 * sr).map { $0 % (sr / 2) == 0 ? 0.8 : 0 }
        for audio in [noise, clicks] {
            let dec = Scripted(decode("تَنْفَرُّ"))
            let eng = StreamingEngine(decoder: dec)
            _ = drive(eng, audio)
            XCTAssertEqual(dec.calls, 0)
            XCTAssertTrue(eng.committed.isEmpty)
        }
    }

    func testSyntheticVoicedAudioPassesTheGate() {
        XCTAssertTrue(StreamingSpeechGate.hasRecentSpeech(voiced(3)))
    }

    // MARK: guards

    func testLoopingPassNeverCommits() {
        let dec = Scripted(decode(String(repeating: "السَّمَاوَاتِ ", count: 12)))
        let eng = StreamingEngine(decoder: dec)
        let snaps = drive(eng, voiced(6))
        XCTAssertGreaterThan(dec.calls, 3)
        XCTAssertTrue(snaps.last!.isEmpty)
    }

    func testNonArabicPassNeverCommits() {
        for text in ["The quick brown fox jumps over the lazy dog", "U. - U. - U. - U. - U. - U."] {
            let eng = StreamingEngine(decoder: Scripted(decode(text)))
            XCTAssertTrue(drive(eng, voiced(6)).last!.isEmpty)
        }
    }

    func testDegenerateWordBlocksButDoesNotPoisonGoodWords() {
        let good = "وَالصَّافَّاتِ صَفًّا فَالزَّاجِرَاتِ زَجْرًا فَالتَّالِيَاتِ"
        let bad = "إِنَّ زَدْنَ" + String(repeating: "ن", count: 40)
        let eng = StreamingEngine(decoder: Scripted(decode(good + " " + bad)))
        let last = drive(eng, voiced(6)).last!
        XCTAssertFalse(last.joined().contains(String(repeating: "ن", count: 6)))
        XCTAssertEqual(Array(last.prefix(4)), Array(good.split(separator: " ").prefix(4).map(String.init)))
    }

    func testLowProbabilityWordsNeverCommit() {
        let eng = StreamingEngine(decoder: Scripted(decode("ترجمة نانسي قنقر", p: 0.2)))
        XCTAssertTrue(drive(eng, voiced(6)).last!.isEmpty)
    }

    func testHallucinationInTrailingSilenceIsNotFlushed() {
        let audio = voiced(4) + [Float](repeating: 0, count: 6 * sr)
        let real = decode("وَالصَّافَّاتِ صَفًّا فَالزَّاجِرَاتِ"), junk = decode("تَنْفَرُّ", p: 0.17)
        let dec = Scripted([{ s in (s.suffix(16_000).map { abs($0) }.max() ?? 0) > 0.01 ? real : junk }])
        let eng = StreamingEngine(decoder: dec)
        let snaps = drive(eng, audio)
        XCTAssertFalse(snaps.last!.contains("تَنْفَرُّ"))
        assertAppendOnly(snaps)
    }

    // MARK: commit rules

    func testCommittedNeverRewrittenWhenHypothesesFlicker() {
        let texts = [
            "وَصَرَهُمْا", "وَالصَّالِّ", "وَالصَّافَّاتِ صَافَّاتِ", "وَالصَّافَّاتِ صَفًّا",
            "وَالصَّافَّاتِ صَفَّةٍ فَالزَّاجِرَ", "وَالصَّافَّاتِ صَفًّا فَالزَّاجِرَاتِ زَجْرَاتِ",
            "وَالصَّافَّاتِ صَفًّا فَالزَّاجِرَاتِ زَجْرًا", "وَالصَّافَّاتِ صَفًّا فَالزَّاجِرَاتِ زَجْرًا فَالتَّجْرَاتِ",
            "صَفًّا فَالزَّاجِرَاتِ زَجْرًا فَالتَّالِيَاتِ ذِكْرًا", "فَالزَّاجِرَاتِ زَجْرًا فَالتَّالِيَاتِ ذِكْرًا إِنَّ",
        ]
        let eng = StreamingEngine(decoder: Scripted(texts.map { t in { _ in self.decode(t) } }))
        let snaps = drive(eng, voiced(9), step: 0.35)
        assertAppendOnly(snaps)
        for w in snaps.last! { XCTAssertFalse(["وَصَرَهُمْا", "وَالصَّالِّ", "صَافَّاتِ", "صَفَّةٍ", "زَجْرَاتِ"].contains(w), w) }
    }

    func testLastWordIsHeldUntilAnotherFollows() {
        let eng = StreamingEngine(decoder: Scripted(decode("وَالصَّافَّاتِ صَفًّا فَالزَّا", p: 0.6)))
        XCTAssertFalse(drive(eng, voiced(6)).last!.contains("فَالزَّا"))
    }

    func testStreamRecoversWhenACommittedWordIsContradicted() {
        let a = "وَالصَّافَّاتِ صَفًّا فَالزَّاجِرَاتِ زَجْرَاتِ زَجْرًا"
        let b = "وَالصَّافَّاتِ صَفًّا فَالزَّاجِرَاتِ زَجْرًا فَالتَّالِيَاتِ ذِكْرًا إِنَّ"
        let seq = Array(repeating: a, count: 3) + Array(repeating: b, count: 6)
        let eng = StreamingEngine(decoder: Scripted(seq.map { t in { _ in self.decode(t) } }))
        let snaps = drive(eng, voiced(10), step: 0.35)
        assertAppendOnly(snaps)
        XCTAssertTrue(snaps.last!.contains("فَالتَّالِيَاتِ"))
    }

    private let saffat = "وَالصَّافَّاتِ صَفًّا فَالزَّاجِرَاتِ زَجْرًا فَالتَّالِيَاتِ ذِكْرًا إِنَّ إِلَهَكُمْ لَوَاحِدٌ"

    /// Committed words after each scripted pass (one poll = one pass).
    private func perPass(_ passes: [String], spacing: Double = 0.4, start: Double = 3) -> [[String]] {
        let eng = StreamingEngine(decoder: Scripted(passes.map { t in { _ in self.decode(t) } }))
        let audio = voiced(start + spacing * Double(passes.count) + 0.5)
        return passes.indices.map { i in
            let pos = Int((start + spacing * Double(i)) * Double(sr))
            _ = eng.poll(samples: Array(audio[..<pos]), total: pos)
            return eng.committed
        }
    }

    func testWrongWordsAreCommittedAsHeardAndAsFastAsRightOnes() {
        let right = saffat.split(separator: " ").map(String.init)
        let wrong = Array(right[..<5]) + ["كُتُبًا"] + Array(right[6...])
        let a = perPass(Array(repeating: right.prefix(7).joined(separator: " "), count: 5))
        let b = perPass(Array(repeating: wrong.prefix(7).joined(separator: " "), count: 5))
        XCTAssertEqual(a.map(\.count), b.map(\.count))
        XCTAssertTrue(b.last!.contains("كُتُبًا"))
        XCTAssertFalse(b.last!.contains("ذِكْرًا"))
    }

    func testAWordThatWasNotHeardIsNotFilledIn() {
        var r = saffat.split(separator: " ").map(String.init)
        r.remove(at: 3)    // زَجْرًا
        let out = perPass(Array(repeating: r.joined(separator: " "), count: 6)).last!
        XCTAssertFalse(out.contains("زَجْرًا"))
        XCTAssertTrue(out.contains("فَالتَّالِيَاتِ"))
    }

    func testTheLastWordIsCommittedWhenTheSpeakerStops() {
        let text = "وَالصَّافَّاتِ صَفًّا فَالزَّاجِرَاتِ"
        let audio = voiced(5) + [Float](repeating: 0, count: 4 * sr)
        let eng = StreamingEngine(decoder: Scripted(decode(text, p: 0.6)))
        let snaps = drive(eng, audio)
        XCTAssertEqual(snaps.last!.last, "فَالزَّاجِرَاتِ")
    }

    func testTokensSplitMidLetterAreRejoined() {
        // آ = D8 A2 split over two byte-level tokens
        let toks = [StreamingToken(bytes: [0x20, 0xD8], p: 0.9), StreamingToken(bytes: [0xA2, 0xD9, 0x85], p: 0.8)]
        let w = StreamingText.tokensToWords(toks)
        XCTAssertEqual(w.count, 1)
        XCTAssertEqual(w[0].word, "آم")
        XCTAssertEqual(w[0].p, 0.8)
    }

    func testSimilarityMatchesDifflib() {
        XCTAssertEqual(StreamingText.similarity("abcd", "bcde"), 0.75, accuracy: 1e-9)
        XCTAssertEqual(StreamingText.similarity("", ""), 1)
        XCTAssertEqual(StreamingText.similarity("abc", "xyz"), 0)
    }

    // MARK: real-model replay (opt-in)

    /// Replays each fixture recording through the engine and the real model on a virtual clock (a decode advances
    /// time by its measured duration), printing the committed text and per-pass latency.
    func testReplayFixturesWithRealModel() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["QURAN_STREAMING_REPLAY"] == "1", "set QURAN_STREAMING_REPLAY=1")
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/audio")
        var files = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        files += (try? FileManager.default.contentsOfDirectory(at: root.appendingPathComponent("mistakes"), includingPropertiesForKeys: nil)) ?? []
        files = files.filter { ["wav", "m4a"].contains($0.pathExtension) }.sorted { $0.path < $1.path }
        if let extra = ProcessInfo.processInfo.environment["QURAN_AUDIO_FILE"] { files = [URL(fileURLWithPath: extra)] }
        if let only = ProcessInfo.processInfo.environment["QURAN_ONLY"] { files = files.filter { $0.lastPathComponent.contains(only) } }
        try XCTSkipIf(files.isEmpty, "no audio")
        let transcriber = QuranTranscriber()
        for url in files {
            let audio = try WAVLoader.load(url: url) + [Float](repeating: 0, count: 5 * sr)
            let eng = StreamingEngine(decoder: transcriber)
            var t = 0.0, loops = 0, maxMs = 0, ms: [Int] = []
            var prevCommitted: [String] = []
            while t < Double(audio.count) / Double(sr) {
                let total = Int(t * 100) * 160
                if let u = eng.poll(samples: Array(audio[..<total].suffix(30 * sr)), total: total) {
                    t += Double(u.ms) / 1000
                    ms.append(u.ms); maxMs = max(maxMs, u.ms)
                    if ProcessInfo.processInfo.environment["QURAN_VERBOSE"] == "1", u.ms > 0 {
                        let pend = zip(u.cur, u.curP).map { String(format: "%@(%.2f)", $0, $1) }.joined(separator: " ")
                        print(String(format: "[pass] t=%.1f n=%d skip=%@ why=%@ | %@ || hyp: %@", t, eng.committed.count, u.skipped, u.why, pend, u.hypothesis.joined(separator: " ")))
                    }
                    if u.skipped == "loop" { loops += 1 }
                    XCTAssertEqual(Array(eng.committed.prefix(prevCommitted.count)), prevCommitted, "committed rewritten")
                    prevCommitted = eng.committed
                } else {
                    t += 0.02
                }
            }
            print("[streaming] \(url.lastPathComponent): \(eng.passes) passes, mean \(ms.reduce(0, +) / max(1, ms.count))ms max \(maxMs)ms, loops \(loops)")
            print("[streaming]   \(eng.committed.joined(separator: " "))")
            XCTAssertFalse(eng.committed.isEmpty, url.lastPathComponent)
        }
    }

    /// Same wiring as RecitationSession: engine commits -> tracker.ingest. Correct recitation must reveal words with no halts.
    func testEngineFeedsStrictTrackerOnCorrectRecitation() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["QURAN_STREAMING_REPLAY"] == "1", "set QURAN_STREAMING_REPLAY=1")
        var url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/audio/Al sajadah ayah 2-4 correct.m4a")
        let custom = ProcessInfo.processInfo.environment["QURAN_AUDIO_FILE"]
        if let custom { url = URL(fileURLWithPath: custom) }
        let audio = try WAVLoader.load(url: url) + [Float](repeating: 0, count: 5 * sr)
        let eng = StreamingEngine(decoder: QuranTranscriber())
        let tracker = RecitationTracker(database: ReplayFixtureTests.database)
        var events: [RecitationTracker.Event] = []
        var t = 0.0
        while t < Double(audio.count) / Double(sr) {
            let total = Int(t * 100) * 160
            let window = Array(audio[..<total].suffix(30 * sr))
            if let u = eng.poll(samples: window, total: total) {
                t += Double(u.ms) / 1000
                let new = tracker.ingest(transcript: eng.committed.suffix(40).joined(separator: " "),
                                         trailingSilence: u.trailingSilence || SpeechActivity.hasTrailingSilence(window), currentPages: ProcessInfo.processInfo.environment["QURAN_PAGE"].flatMap(Int.init).map { $0...$0 })
                if custom != nil, !new.isEmpty { print(String(format: "[ev] t=%.1f committed=%d events=%d first=%@", t, eng.committed.count, new.count, "\(new[0])")) }
                events += new
            } else { t += 0.02 }
        }
        let recited = events.filter { if case .recited = $0 { return true } else { return false } }.count
        let halts = events.filter { if case .halted = $0 { return true } else { return false } }
        print("[streaming] tracker recited=\(recited) halts=\(halts)")
        print("[streaming] committed: \(eng.committed.joined(separator: " "))")
        if custom != nil {
            let flat = ReplayFixtureTests.database.flatWords
            for e in events {
                switch e {
                case .recited(let i): print("[ev] recited \(flat[i].surah):\(flat[i].ayahNumber) w\(flat[i].wordIndexInAyah + 1)")
                case .halted(let i, let r, let h): print("[ev] HALT \(flat[i].surah):\(flat[i].ayahNumber) w\(flat[i].wordIndexInAyah + 1) \(r) heard \(h)")
                case .identified(let i, let p): print("[ev] identified \(flat[i].surah):\(flat[i].ayahNumber) w\(flat[i].wordIndexInAyah + 1) prov=\(p)")
                case .reopened: print("[ev] reopened")
                case .resumed: print("[ev] resumed")
                case .shown: break
                }
            }
            return
        }
        XCTAssertTrue(halts.isEmpty)
        XCTAssertGreaterThan(recited, 40)
    }
}
