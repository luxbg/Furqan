import Foundation

/// One decode tick as the live loop saw it - enough to replay the
/// tracker deterministically without audio or Metal.
struct HypothesisFrame: Codable, Equatable {
    var t: Double
    var transcript: String
    var trailingSilence: Bool
    var minTokenP: Float?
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
}

struct ReplayMetrics: CustomStringConvertible {
    var injected = 0
    var detected = 0
    var reasonMatches = 0
    var falseHalts: [Int] = []
    var missed: [InjectedMistake] = []
    var recitedWords = 0
    var finalFrontier = 0

    var description: String {
        "injected=\(injected) detected=\(detected) reasonOK=\(reasonMatches) missed=\(missed.count) "
            + "falseHalts=\(falseHalts.count) recited=\(recitedWords) finalFrontier=\(finalFrontier)"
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
            for event in tracker.ingest(transcript: frame.transcript, trailingSilence: frame.trailingSilence) {
                out.append(TimedEvent(t: frame.t, event: event))
            }
        }
        return out
    }

    /// Offline equivalent of `RecitationSession`'s tick loop over `samples`
    /// (16 kHz): same window sizes, VAD gate and ~0.25 s cadence.
    /// `transcribe` is the (slow) ASR; the returned frames are the goldens.
    static func generateFrames(
        samples: [Float], tracker: RecitationTracker, transcribe: ([Float]) -> String, tick: Double = 0.25
    ) -> [HypothesisFrame] {
        var frames: [HypothesisFrame] = []
        var t = tick
        let total = Double(samples.count) / 16_000
        while t <= total + tick {
            let end = min(samples.count, Int(t * 16_000))
            let all = Array(samples[max(0, end - 16_000 * 30)..<end])
            t += tick
            guard SpeechActivity.hasRecentSpeech(all) else { continue }
            let seconds = tracker.isLocked ? 8 : 14
            let transcript = transcribe(Array(all.suffix(16_000 * seconds)))
            let frame = HypothesisFrame(
                t: Double(end) / 16_000, transcript: transcript, trailingSilence: SpeechActivity.hasTrailingSilence(all)
            )
            frames.append(frame)
            _ = tracker.ingest(transcript: transcript, trailingSilence: frame.trailingSilence)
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
        m.falseHalts = halts.keys.filter { !expectedIndices.contains($0) }.sorted()
        m.recitedWords = recited.count
        m.finalFrontier = (recited.max() ?? -1) + 1
        return m
    }
}
