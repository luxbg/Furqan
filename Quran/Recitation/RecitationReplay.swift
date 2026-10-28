import Foundation

/// One decode tick as the live loop saw it - enough to replay the
/// tracker deterministically without audio or Metal.
struct HypothesisFrame: Codable, Equatable {
    var t: Double
    /// Words with `RecitationTracker.pauseToken` after stopped-on ones.
    var transcript: String
    var trailingSilence: Bool
    var minTokenP: Float?
    /// The front end's final-word count (`Update.settled`), when it reports one.
    var settled: Int?
    var waqf: [Int: WaqfEvidence]?

    /// The ASR poll this frame recorded.
    var update: CausalStreamingASR.Update {
        var words: [String] = []
        var pauses: Set<Int> = []
        for token in transcript.split(separator: " ") {
            if token == RecitationTracker.pauseToken { if !words.isEmpty { pauses.insert(words.count - 1) } } else { words.append(String(token)) }
        }
        return .init(committed: words, preview: [], pauseAfter: pauses, trailingSilence: trailingSilence, chunks: 1, ms: 0,
                     settled: settled, waqf: waqf ?? [:])
    }
}

/// A deliberately injected recitation error, 1-based ayah word position.
struct InjectedMistake: Codable, Equatable {
    var surah: Int
    var ayah: Int
    var word: Int
    /// "wrong" | "skip" | "tashkeel" | "backtrack" (backtrack = informational,
    /// must NOT halt).
    var kind: String
    var t: Double?
}

struct ReplayExpectation: Codable, Equatable {
    var startSurah: Int
    var startAyah: Int
    var mistakes: [InjectedMistake]
    var notes: String?
    /// Words the model mishears on this recording (said right, transcribed wrong). Flagged by design (the model is
    /// trusted), so not counted as false halts; listed so a better model shows up as these disappearing.
    var modelErrors: [InjectedMistake]?
}

struct ReplayMetrics: CustomStringConvertible {
    var injected = 0
    var detected = 0
    var reasonMatches = 0
    var falseHalts: [Int] = []
    var modelErrorsFlagged = 0
    var missed: [InjectedMistake] = []
    var recitedWords = 0
    var finalFrontier = 0

    var description: String {
        "injected=\(injected) detected=\(detected) reasonOK=\(reasonMatches) missed=\(missed.count) "
            + "falseHalts=\(falseHalts.count) modelErrors=\(modelErrorsFlagged) recited=\(recitedWords) finalFrontier=\(finalFrontier)"
    }
}

enum RecitationReplay {
    struct TimedEvent: Equatable {
        let t: Double
        let event: RecitationTracker.Event
    }

    static func run(frames: [HypothesisFrame], tracker: RecitationTracker) -> [TimedEvent] {
        var out: [TimedEvent] = []
        for frame in frames {
            for event in tracker.ingest(frame.update, trailingSilence: frame.trailingSilence) {
                out.append(TimedEvent(t: frame.t, event: event))
            }
        }
        return out
    }

    /// Offline equivalent of `RecitationSession`'s tick loop over `samples` (16 kHz): the same front end polled every
    /// 50 ms of audio, the same silence rule; one frame per poll that decoded. The returned frames are the goldens.
    static func generateFrames(samples: [Float], asr: LiveASR) -> [HypothesisFrame] {
        var frames: [HypothesisFrame] = []
        let padded = samples + [Float](repeating: 0, count: 16_000 * 2)
        var total = 0
        while total < padded.count {
            total = min(padded.count, total + 800)
            let window = Array(padded[max(0, total - 16_000 * 30)..<total])
            let u = asr.poll(samples: window, total: total)
            guard u.chunks > 0 else { continue }
            let silent = u.trailingSilence || (SpeechActivity.hasTrailingSilence(window)
                && SpeechActivity.hasTrailingSilence(Array(window.dropLast(asr.chunkMs * 16 + 400))))
            frames.append(HypothesisFrame(
                t: Double(total) / 16_000,
                transcript: RecitationTracker.transcript(words: u.committed + u.preview, pauseAfter: u.pauseAfter),
                trailingSilence: silent, settled: u.settled, waqf: u.waqf.isEmpty ? nil : u.waqf
            ))
        }
        return frames
    }

    static func metrics(events: [TimedEvent], expectation: ReplayExpectation, database: QuranDatabase) -> ReplayMetrics {
        var m = ReplayMetrics()
        func flatIndex(_ surah: Int, _ ayah: Int, _ word: Int) -> Int? {
            guard let ai = database.ayahs.firstIndex(where: { $0.surah == surah && $0.ayahNumber == ayah }) else { return nil }
            return database.flatStart(ofAyahIndex: ai) + word - 1
        }
        var halts: [Int: HaltReason] = [:]
        var recited = Set<Int>()
        for e in events {
            switch e.event {
            case .mistake(let index, let reason, _): halts[index] = reason
            case .recited(let index): recited.insert(index)
            default: break
            }
        }
        let mistakes = expectation.mistakes.filter { $0.kind != "backtrack" }
        var expectedIndices = Set<Int>()
        for mistake in mistakes {
            m.injected += 1
            guard let index = flatIndex(mistake.surah, mistake.ayah, mistake.word) else { continue }
            expectedIndices.insert(index)
            if let reason = halts[index] {
                m.detected += 1
                let want: HaltReason = ["wrong": .wrongWord, "skip": .skippedWord, "tashkeel": .tashkeel][mistake.kind] ?? .wrongWord
                if reason == want { m.reasonMatches += 1 }
            } else {
                m.missed.append(mistake)
            }
        }
        let modelErrors = Set((expectation.modelErrors ?? []).compactMap { flatIndex($0.surah, $0.ayah, $0.word) })
        m.modelErrorsFlagged = halts.keys.filter { modelErrors.contains($0) }.count
        m.falseHalts = halts.keys.filter { !expectedIndices.contains($0) && !modelErrors.contains($0) }.sorted()
        m.recitedWords = recited.count
        m.finalFrontier = (recited.max() ?? -1) + 1
        return m
    }
}
