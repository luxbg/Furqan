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
        let files = audioFiles()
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
