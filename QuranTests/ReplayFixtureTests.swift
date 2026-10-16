import XCTest
@testable import Quran

/// Recorded-audio pipeline: audio -> (slow, opt-in) Whisper goldens ->
/// (fast) tracker replay + metrics against the injected-mistake list.
final class ReplayFixtureTests: XCTestCase {
    static let database = QuranDatabase()
    private let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures")
    private let audioExtensions: Set<String> = ["wav", "m4a", "mp3"]

    private func audioFiles() -> [URL] {
        let dir = fixtures.appendingPathComponent("audio")
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        return files.filter { audioExtensions.contains($0.pathExtension.lowercased()) }.sorted { $0.path < $1.path }
    }

    private func expectation(for audio: URL) throws -> ReplayExpectation {
        let url = audio.deletingPathExtension().appendingPathExtension("expected.json")
        return try JSONDecoder().decode(ReplayExpectation.self, from: Data(contentsOf: url))
    }

    private func goldenURL(for audio: URL) -> URL {
        fixtures.appendingPathComponent("hypotheses").appendingPathComponent(audio.deletingPathExtension().lastPathComponent + ".json")
    }

    /// Slow: decodes every fixture with the real model and rewrites goldens.
    func testRegenerateGoldens() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["QURAN_REGEN_GOLDENS"] == "1", "set QURAN_REGEN_GOLDENS=1")
        var files = audioFiles()
        if let only = ProcessInfo.processInfo.environment["QURAN_ONLY"] { files = files.filter { $0.lastPathComponent.contains(only) } }
        try XCTSkipIf(files.isEmpty, "no audio fixtures")
        let transcriber = QuranTranscriber()
        for audio in files {
            let samples = try WAVLoader.load(url: audio)
            let tracker = RecitationTracker(database: Self.database)
            var decodeTimes: [Double] = []
            let frames = RecitationReplay.generateFrames(samples: samples, tracker: tracker) { window in
                let start = Date()
                defer { decodeTimes.append(Date().timeIntervalSince(start)) }
                return transcriber.transcribe(samples: window)
            }
            try JSONEncoder().encode(frames).write(to: goldenURL(for: audio))
            decodeTimes.sort()
            if let p50 = decodeTimes[safe: decodeTimes.count / 2], let p95 = decodeTimes[safe: decodeTimes.count * 95 / 100] {
                print("[replay] \(audio.lastPathComponent): \(frames.count) frames, decode p50=\(p50)s p95=\(p95)s")
            }
        }
    }

    /// Diagnostic (QURAN_WINDOWS=1): transcript quality vs window length on
    /// the correct recording - fraction of words that belong to ayahs 2-4,
    /// and repetition-loop count.
    func testWindowQuality() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["QURAN_WINDOWS"] == "1", "set QURAN_WINDOWS=1")
        guard let audio = audioFiles().first(where: { $0.lastPathComponent.contains("2-4 correct") }) else { throw XCTSkip("no audio") }
        let samples = try WAVLoader.load(url: audio)
        let db = Self.database
        var truth = Set<String>()
        for a in 2...4 {
            let ai = db.ayahs.firstIndex { $0.surah == 32 && $0.ayahNumber == a }!
            truth.formUnion(db.ayahs[ai].groundTruthSkeletonWords)
        }
        let transcriber = QuranTranscriber()
        let total = Double(samples.count) / 16_000
        for window in [5.0, 6.0, 8.0, 10.0] {
            var good = 0, all = 0, loops = 0, points = 0
            var t = 6.0
            while t < total {
                let end = Int(t * 16_000)
                let start = max(0, end - Int(window * 16_000))
                let text = transcriber.transcribe(samples: Array(samples[start..<end]))
                let words = text.split(separator: " ").map { normalizeArabicSkeleton(String($0)) }.filter { !$0.isEmpty }
                all += words.count
                good += words.filter { truth.contains($0) }.count
                if HypothesisStabilizer.indicesAfterCollapsingLoops(words).count < words.count { loops += 1 }
                points += 1
                t += 1.0
            }
            print("[window] \(window)s: words=\(all) inTruth=\(good) (\(all == 0 ? 0 : good * 100 / all)%) loopDecodes=\(loops)/\(points)")
        }
    }

    /// Diagnostic (QURAN_CONCURRENCY=1): does decoding on 2 streams at once
    /// beat 1 stream? Reports per-decode time and decodes/second.
    func testConcurrentStreams() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["QURAN_CONCURRENCY"] == "1", "set QURAN_CONCURRENCY=1")
        guard let audio = audioFiles().first else { throw XCTSkip("no audio") }
        let samples = try WAVLoader.load(url: audio)
        let window = Array(samples[(16_000 * 10)..<(16_000 * 18)])
        let transcriber = QuranTranscriber(streams: 3)
        for streams in [1, 2, 3] {
            let perStream = 6
            var durations: [[Double]] = Array(repeating: [], count: streams)
            let lock = NSLock()
            let wall = Date()
            DispatchQueue.concurrentPerform(iterations: streams) { s in
                for _ in 0..<perStream {
                    let start = Date()
                    _ = transcriber.transcribe(samples: window, stream: s)
                    let d = Date().timeIntervalSince(start)
                    lock.lock(); durations[s].append(d); lock.unlock()
                }
            }
            let total = Date().timeIntervalSince(wall)
            let all = durations.flatMap { $0 }.sorted()
            print("[concurrency] streams=\(streams) per-decode p50=\(Int(all[all.count / 2] * 1000))ms throughput=\(String(format: "%.1f", Double(all.count) / total))/s")
        }
    }

    /// Diagnostic (QURAN_MARGIN=1): encoder context margin vs decode time
    /// and transcript quality.
    func testAudioContextMargin() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["QURAN_MARGIN"] == "1", "set QURAN_MARGIN=1")
        guard let audio = audioFiles().first(where: { $0.lastPathComponent.contains("2-4 correct") }) else { throw XCTSkip("no audio") }
        let samples = try WAVLoader.load(url: audio)
        let db = Self.database
        var truth = Set<String>()
        for a in 2...4 {
            let ai = db.ayahs.firstIndex { $0.surah == 32 && $0.ayahNumber == a }!
            truth.formUnion(db.ayahs[ai].groundTruthSkeletonWords)
        }
        let transcriber = QuranTranscriber()
        for (margin, rounding) in [(64, 64), (32, 32), (16, 16), (8, 8)] {
            var good = 0, all = 0, ms: [Double] = []
            var t = 8.0
            while t < Double(samples.count) / 16_000 {
                let end = Int(t * 16_000)
                let start = Date()
                let text = transcriber.transcribeDetailed(
                    samples: Array(samples[(end - 8 * 16_000)..<end]), audioContextMargin: margin, audioContextRounding: rounding
                ).text
                ms.append(Date().timeIntervalSince(start) * 1000)
                let words = text.split(separator: " ").map { normalizeArabicSkeleton(String($0)) }.filter { !$0.isEmpty }
                all += words.count
                good += words.filter { truth.contains($0) }.count
                t += 1
            }
            ms.sort()
            print("[margin] margin=\(margin) rounding=\(rounding): decode p50=\(Int(ms[ms.count / 2]))ms inTruth=\(all == 0 ? 0 : good * 100 / all)%")
        }
    }

    /// Diagnostic (QURAN_TIMING=1): Whisper decode time per window length.
    func testDecodeTiming() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["QURAN_TIMING"] == "1", "set QURAN_TIMING=1")
        guard let audio = audioFiles().first else { throw XCTSkip("no audio") }
        let samples = try WAVLoader.load(url: audio)
        let transcriber = QuranTranscriber()
        for seconds in [3, 4, 5, 6, 8] {
            let window = Array(samples[(16_000 * 10)..<(16_000 * (10 + seconds))])
            var times: [Double] = []
            var tokens = 0
            for _ in 0..<6 {
                let start = Date()
                let r = transcriber.transcribeDetailed(samples: window)
                times.append(Date().timeIntervalSince(start))
                tokens = r.tokenProbabilities.count
            }
            times.sort()
            print("[timing]   tokens=\(tokens)")
            print("[timing] window=\(seconds)s decode p50=\(String(format: "%.0f", times[times.count / 2] * 1000))ms min=\(String(format: "%.0f", times[0] * 1000))ms")
        }
    }

    /// Wait-for-agreement vs single-decode commit vs +tentative last word,
    /// on the same goldens: identical halts and final position, earlier
    /// first-visible times.
    func testLatencyModesKeepOutcomeAndGainSpeed() throws {
        let files = audioFiles().filter { FileManager.default.fileExists(atPath: goldenURL(for: $0).path) }
        try XCTSkipIf(files.isEmpty, "no goldens")
        for audio in files {
            let frames = try JSONDecoder().decode([HypothesisFrame].self, from: Data(contentsOf: goldenURL(for: audio)))
            func run(immediate: Bool, tentative: Bool) -> (times: [Int: Double], halts: [Int], frontier: Int) {
                let tracker = RecitationTracker(database: Self.database)
                var s = RecitationStrictness()
                s.commitMatchesImmediately = immediate
                s.tentativeLastWord = tentative
                tracker.strictness = s
                var times: [Int: Double] = [:]
                var halts = Set<Int>()
                for e in RecitationReplay.run(frames: frames, tracker: tracker) {
                    switch e.event {
                    case .shown(let i): if times[i] == nil { times[i] = e.t }
                    case .halted(let i, _, _): halts.insert(i)
                    default: break
                    }
                }
                return (times, halts.sorted(), tracker.machine.frontier)
            }
            let base = run(immediate: false, tentative: false)
            let mid = run(immediate: true, tentative: false)
            let top = run(immediate: true, tentative: true)
            func gain(_ x: [Int: Double]) -> (Double, Int, Int) {
                let g = base.times.keys.compactMap { k in x[k].map { base.times[k]! - $0 } }
                return (g.isEmpty ? 0 : g.reduce(0, +) / Double(g.count), g.filter { $0 > 0 }.count, g.filter { $0 < 0 }.count)
            }
            let m = gain(mid.times), t = gain(top.times)
            print("[latency] \(audio.lastPathComponent): immediate gain=\(String(format: "%.2f", m.0))s | +tentative gain=\(String(format: "%.2f", t.0))s earlier=\(t.1) later=\(t.2)")
            XCTAssertEqual(base.halts, mid.halts, audio.lastPathComponent)
            XCTAssertEqual(base.halts, top.halts, audio.lastPathComponent)
            XCTAssertEqual(base.frontier, mid.frontier, audio.lastPathComponent)
            XCTAssertEqual(base.frontier, top.frontier, audio.lastPathComponent)
        }
    }

    /// Surah 41:45 has the same text as 11:110; only the next ayah tells
    /// them apart. Identification must wait for it, then lock at ayah 45's
    /// first word (not mid-ayah) and track on through 41:46-47.
    func testIdentifiesSurah41Ayah45NotHud() throws {
        guard let audio = audioFiles().first(where: { $0.lastPathComponent.hasPrefix("surah 41 ayah4 45") }),
              FileManager.default.fileExists(atPath: goldenURL(for: audio).path) else { throw XCTSkip("no golden") }
        let frames = try JSONDecoder().decode([HypothesisFrame].self, from: Data(contentsOf: goldenURL(for: audio)))
        let db = Self.database
        let tracker = RecitationTracker(database: db)
        let events = RecitationReplay.run(frames: frames, tracker: tracker).map(\.event)
        let ayah45 = db.ayahs.firstIndex { $0.surah == 41 && $0.ayahNumber == 45 }!
        let identified = events.compactMap { e -> Int? in if case .identified(let i, _) = e { return i } else { return nil } }
        XCTAssertEqual(identified, [db.flatStart(ofAyahIndex: ayah45)])
        XCTAssertFalse(events.contains(.reopened))
        let ayah47 = db.ayahs.firstIndex { $0.surah == 41 && $0.ayahNumber == 47 }!
        XCTAssertGreaterThan(tracker.machine.frontier, db.flatStart(ofAyahIndex: ayah47) + 10)
    }

    /// Diagnostic: prints the tracker's event timeline for every golden.
    func testPrintTimelines() throws {
        let files = audioFiles().filter { FileManager.default.fileExists(atPath: goldenURL(for: $0).path) }
        try XCTSkipIf(files.isEmpty, "no goldens")
        let db = Self.database
        for audio in files {
            let frames = try JSONDecoder().decode([HypothesisFrame].self, from: Data(contentsOf: goldenURL(for: audio)))
            let tracker = RecitationTracker(database: db)
            print("[timeline] === \(audio.lastPathComponent) (\(frames.count) frames)")
            var lastTranscript = ""
            for frame in frames {
                let events = tracker.ingest(transcript: frame.transcript, trailingSilence: frame.trailingSilence)
                if frame.transcript != lastTranscript {
                    print("[timeline] t=\(String(format: "%.2f", frame.t)) sil=\(frame.trailingSilence) \"\(frame.transcript)\"")
                    lastTranscript = frame.transcript
                }
                for e in events {
                    func label(_ i: Int) -> String {
                        guard db.flatWords.indices.contains(i) else { return "end" }
                        let w = db.flatWords[i]
                        return "\(w.surah):\(w.ayahNumber)#\(w.wordIndexInAyah + 1) \(w.groundTruth)"
                    }
                    switch e {
                    case .identified(let i, let p): print("[timeline]   -> identified\(p ? " (prov)" : "") at \(label(i))")
                    case .reopened: print("[timeline]   -> reopened")
                    case .recited(let i): print("[timeline]   -> recited \(label(i))")
                    case .halted(let i, let r, let heard): print("[timeline]   -> HALT \(r) at \(label(i)) heard \"\(heard)\"")
                    case .resumed: print("[timeline]   -> resumed")
                    case .shown(let i): print("[timeline]   -> shown \(label(i))")
                    }
                }
            }
            print("[timeline] final frontier=\(tracker.machine.frontier) \(tracker.machine.frontier < db.flatWords.count ? "next=\(db.flatWords[tracker.machine.frontier].groundTruth)" : "") halt=\(String(describing: tracker.machine.halt))")
        }
    }

    /// Fast: golden hypotheses through the tracker; every injected mistake
    /// must halt, nothing else may.
    func testGoldenHypothesesMatchInjectedMistakes() throws {
        let files = audioFiles().filter { FileManager.default.fileExists(atPath: goldenURL(for: $0).path) }
        try XCTSkipIf(files.isEmpty, "no golden hypotheses yet - add audio + run testRegenerateGoldens")
        for audio in files {
            let frames = try JSONDecoder().decode([HypothesisFrame].self, from: Data(contentsOf: goldenURL(for: audio)))
            guard let expected = try? expectation(for: audio) else {
                print("[replay] \(audio.lastPathComponent): no .expected.json yet - skipped")
                continue
            }
            let tracker = RecitationTracker(database: Self.database)
            let events = RecitationReplay.run(frames: frames, tracker: tracker)
            let metrics = RecitationReplay.metrics(events: events, expectation: expected, database: Self.database)
            print("[replay] \(audio.lastPathComponent): \(metrics)")
            XCTAssertEqual(metrics.missed.count, 0, "\(audio.lastPathComponent) missed injected mistakes: \(metrics.missed)")
            XCTAssertEqual(metrics.falseHalts.count, 0, "\(audio.lastPathComponent) false halts at flat \(metrics.falseHalts)")
        }
    }
}

private extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}
