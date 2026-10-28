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

    /// Same file through the live loop's ASR -> tracker path (QURAN_TRACK=1; QURAN_ROLLING=1 for the rolling window): prints
    /// each judged word and mistake.
    func testTrackFile() throws {
        let env = ProcessInfo.processInfo.environment
        try XCTSkipUnless(env["QURAN_TRACK"] == "1", "set QURAN_TRACK=1")
        let path = try XCTUnwrap(env["QURAN_AUDIO_FILE"], "set QURAN_AUDIO_FILE")
        var samples = try WAVLoader.load(url: URL(fileURLWithPath: path))
        samples += [Float](repeating: 0, count: 16_000 * 2)
        let database = QuranDatabase()
        let tracker = RecitationTracker(database: database)
        let asr: LiveASR = env["QURAN_ROLLING"] == "1"
            ? RollingStreamingASR(model: CausalWhisperModel(), shadowModel: CausalWhisperModel(),
                                  quranWords: Set(database.flatWords.map { StreamingText.skeleton($0.groundTruth) }))
            : CausalStreamingASR(model: CausalWhisperModel())
        var total = 0
        while total < samples.count {
            total = min(samples.count, total + 800)
            let window = Array(samples[max(0, total - 16_000 * 30)..<total])
            let u = asr.poll(samples: window, total: total)
            let silent = u.trailingSilence || (SpeechActivity.hasTrailingSilence(window)
                && SpeechActivity.hasTrailingSilence(Array(window.dropLast(asr.chunkMs * 16 + 400))))
            if u.chunks > 0 {
                print(String(format: "[track] %6.2fs", Double(total) / 16_000), "heard: \(u.committed.suffix(3).joined(separator: " ")) | \(u.preview.joined(separator: " "))\(u.trailingSilence ? " [asr-pause]" : "")\(silent ? " [silent]" : "")")
            }
            for event in tracker.ingest(transcript: RecitationTracker.transcript(words: u.committed + u.preview, pauseAfter: u.pauseAfter),
                                        trailingSilence: silent) {
                switch event {
                case .identified(let i, _): print("[track] identified \(database.flatWords[i].surah):\(database.flatWords[i].ayahNumber)")
                case .recited(let i): print(String(format: "[track] %6.2fs", Double(total) / 16_000), "ok \(database.flatWords[i].ayahNumber):\(database.flatWords[i].wordIndexInAyah + 1) \(database.flatWords[i].groundTruth)")
                case .halted(let i, let reason, let heard):
                    print(String(format: "[track] %6.2fs", Double(total) / 16_000), "MISTAKE \(reason) \(database.flatWords[i].ayahNumber):\(database.flatWords[i].wordIndexInAyah + 1) expected \(database.flatWords[i].groundTruth) heard \(heard)")
                default: break
                }
            }
        }
    }

    /// QURAN_ROLLING=1 QURAN_AUDIO_FILE=<16 kHz wav> [QURAN_OUT=<txt>]: the rolling-window front end on a long recording,
    /// fed like the live loop (50 ms polls); prints window cuts, compute vs audio time, and the final transcript.
    func testRollingFile() throws {
        let env = ProcessInfo.processInfo.environment
        try XCTSkipUnless(env["QURAN_ROLLING"] == "1", "set QURAN_ROLLING=1")
        let path = try XCTUnwrap(env["QURAN_AUDIO_FILE"], "set QURAN_AUDIO_FILE")
        var samples = try WAVLoader.load(url: URL(fileURLWithPath: path))
        samples += [Float](repeating: 0, count: 16_000 * 3)
        let asr = RollingStreamingASR(model: CausalWhisperModel(), shadowModel: env["QURAN_NO_SHADOW"] == "1" ? nil : CausalWhisperModel(),
                                      quranWords: Set(QuranDatabase().flatWords.map { StreamingText.skeleton($0.groundTruth) }))
        let t0 = Date()
        var total = 0, chunks = 0
        var last = CausalStreamingASR.Update(committed: [], preview: [], pauseAfter: [], trailingSilence: true, chunks: 0, ms: 0)
        while total < samples.count {
            total = min(samples.count, total + 800)
            last = asr.poll(samples: Array(samples[max(0, total - 16_000 * 30)..<total]), total: total)
            chunks += last.chunks
        }
        // drain: catch-up is capped per poll
        for _ in 0..<400 { last = asr.poll(samples: [], total: total); chunks += last.chunks; if last.chunks == 0 { break } }
        let words = last.committed + last.preview
        print(String(format: "[rolling-test] audio %.0fs compute %.0fs chunks %d words %d", Double(samples.count) / 16_000, Date().timeIntervalSince(t0), chunks, words.count))
        print("[rolling-test] \(words.joined(separator: " "))")
        if let out = env["QURAN_OUT"] { try words.joined(separator: " ").write(toFile: out, atomically: true, encoding: .utf8) }
    }

    func testRollingJoinAndMuqattaat() {
        let head = "فَاتَّقُوا النَّارَ الَّتِي وَقُودُهَا النَّاسُ وَالْحِجَارَةُ أُعِدَّتْ لِلْكَافِرِينَ".split(separator: " ").map(String.init)
        let new = "لِلْكَافِرِينَ وَبَشِّرِ الَّذِينَ آمَنُوا".split(separator: " ").map(String.init)
        XCTAssertEqual(RollingStreamingASR.joinOverlap(head, new, settled: true), head + new.dropFirst())
        let glued = "بِسْمِ اللَّهِ الرَّحْمَنِ الرَّحِيمِالمَّ ذَلِكَ".split(separator: " ").map(String.init)
        XCTAssertEqual(RollingStreamingASR.dropMuqattaat(glued).words.map(StreamingText.skeleton), ["بسم", "الله", "الرحمن", "الرحيم", "ذلك"])
        XCTAssertEqual(RollingStreamingASR.dropMuqattaat(["الم", "ذلك"]).words, ["ذلك"])
        XCTAssertEqual(RollingStreamingASR.dropMuqattaat(["قال", "ألم", "أقل"]).words, ["قال", "ألم", "أقل"])
        let words: Set<String> = ["ذلك", "الكتاب", "المفلحون", "ان"]
        XCTAssertEqual(RollingStreamingASR.dropMuqattaat(["المالمذَلِكَ", "الْكِتَابُ"], quranWords: words).words, ["ذَلِكَ", "الْكِتَابُ"])
        XCTAssertEqual(RollingStreamingASR.dropMuqattaat(["الْمُفْلِحُونَ", "إِنَّ"], quranWords: words).words, ["الْمُفْلِحُونَ", "إِنَّ"])
        XCTAssertEqual(RollingStreamingASR.dropMuqattaat(["قَالَ", "الم"], quranWords: words).words, ["قَالَ", "الم"])
    }
}
