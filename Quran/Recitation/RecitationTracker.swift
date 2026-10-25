import Foundation

/// Transcript-in, events-out core of live recitation: identification,
/// stabilization, strict state machine. No mic/ASR/UI - `RecitationSession`
/// drives it from live audio, tests and the replay harness from recorded
/// or synthetic hypotheses, so both exercise the identical logic.
nonisolated final class RecitationTracker {
    enum Event: Equatable {
        case identified(flatIndex: Int, provisional: Bool)
        /// A provisional lock failed verification and was dropped.
        case reopened
        /// Frontier word `flatIndex` was recited correctly (revealed).
        case recited(flatIndex: Int)
        case halted(flatIndex: Int, reason: HaltReason, heard: String)
        /// A halt cleared (the expected word was recited correctly).
        case resumed
        /// Word `flatIndex` first became visible - possibly tentatively,
        /// a decode before `.recited` confirms it. Latency is measured on
        /// this.
        case shown(flatIndex: Int)
    }

    let database: QuranDatabase
    private(set) var machine = RecitationStateMachine()
    private var anchorWords: [String] = []
    private var previousSkeletons: [String] = []
    private var excludedAyahIndices: Set<Int> = []
    private var lastHalt: HaltReason?
    private var lastReportedError: RecitationStateMachine.FrontierError?
    /// Confirmed machine plus a tentative last-word extension - what the
    /// UI shows. Equal to `machine` whenever nothing is tentative.
    private var displayMachine: RecitationStateMachine?
    private var shownFrontier = 0
    private var ledger = MistakeLedger()
    /// Latest reason/heard text per flagged word, for the mistake popover.
    private var notes: [Int: MistakeNote] = [:]
    /// Words attempted in earlier locks of this session (pause/resume relocks).
    private var bankedAttempted = 0
    /// Recent decodes seen while unlocked, replayed on lock (see `identify`).
    private var unlockedFrames: [(words: [ObservedWord], trailingSilence: Bool)] = []
    private static let maxBufferedFrames = 80
    private static let minReplayMatches = 3
    private static let anchorWordCount = 3
    private static let basmala = ["بسم", "الله", "الرحمن", "الرحيم"]

    var strictness = RecitationStrictness() {
        didSet { machine.strictness = strictness }
    }

    init(database: QuranDatabase) {
        self.database = database
    }

    var isLocked: Bool { machine.isLocked }

    /// The reciter overruled a counted mistake (the ASR misheard): uncount it.
    func dismissMistake(flatIndex: Int) { ledger.dismiss(flatIndex) }

    /// Relock (pause/resume): the lock state restarts, but the session's
    /// counted mistakes and attempted words carry over.
    func reset() {
        bankedAttempted += attemptedInLock
        ledger.clearCandidates()
        machine = RecitationStateMachine()
        machine.strictness = strictness
        anchorWords = []
        previousSkeletons = []
        excludedAyahIndices = []
        lastHalt = nil
        lastReportedError = nil
        displayMachine = nil
        shownFrontier = 0
        unlockedFrames = []
    }

    /// Words recited in the current lock, plus the mistaken word the reciter is stuck on.
    private var attemptedInLock: Int {
        guard machine.isLocked else { return 0 }
        return max(0, machine.frontier - machine.start) + (ledger.confirmed.contains(machine.frontier) ? 1 : 0)
    }

    func snapshot() -> RecitationProgressSnapshot {
        RecitationProgressTracker.snapshot(
            machine: displayMachine ?? machine, database: database,
            mistakes: ledger.confirmed, attempted: bankedAttempted + attemptedInLock, notes: notes
        )
    }

    /// Feeds one fresh full re-decode of the rolling audio window.
    func ingest(transcript: String, trailingSilence: Bool, currentPages: ClosedRange<Int>? = nil) -> [Event] {
        let words = Self.observedWords(from: transcript)
        guard machine.isLocked else { return identify(words: words, trailingSilence: trailingSilence, currentPages: currentPages) }
        return ingestLocked(words: words, trailingSilence: trailingSilence)
    }

    private static func identificationTail(_ words: [ObservedWord]) -> [String] {
        var tail = Array(words.map(\.skeleton).suffix(25))
        // A spoken basmala isn't part of any surah's own text.
        if tail.count > 4, Array(tail.prefix(4)) == basmala { tail.removeFirst(4) }
        return tail
    }

    private func identify(words: [ObservedWord], trailingSilence: Bool, currentPages: ClosedRange<Int>?) -> [Event] {
        unlockedFrames.append((words, trailingSilence))
        if unlockedFrames.count > Self.maxBufferedFrames { unlockedFrames.removeFirst() }
        guard let result = AyahAligner.identifyAyah(
            tailWords: Self.identificationTail(words), database: database, currentPages: currentPages,
            excluding: excludedAyahIndices
        ) else { return [] }

        // Identification can lag the recitation by many seconds (a text
        // shared with another ayah only resolves once the next ayah's
        // words are heard), by which time the rolling window has dropped
        // the opening words. Re-feed the buffered decodes from the
        // earliest one that still aligns to the resolved ayah, so the
        // lock lands where the reciter actually began and the words
        // heard meanwhile are revealed, instead of locking mid-ayah on a
        // window the reciter has already moved past.
        let ayah = database.ayahs[result.ayahIndex]
        let ayahStart = database.flatStart(ofAyahIndex: result.ayahIndex)
        let windowEnd = min(database.flatWords.count, ayahStart + ayah.groundTruthSkeletonWords.count + 6)
        let window = database.flatWords[ayahStart..<windowEnd].map(\.skeleton)
        var replayFrom = unlockedFrames.count - 1
        var lockAt = result.flatPosition
        for (k, frame) in unlockedFrames.enumerated().dropLast() {
            let tail = Self.identificationTail(frame.words)
            guard let alignment = AyahAligner.align(observed: tail, candidate: window, freeLeadingCandidate: true),
                  alignment.cost <= AyahAligner.maxConsecutiveErrors,
                  alignment.steps.filter({ $0.kind == .match }).count >= Self.minReplayMatches
            else { continue }
            let position = ayahStart + alignment.candidateStart
            if position < lockAt { lockAt = position; replayFrom = k }
        }
        // The identifying frame itself is left for the next tick (as when
        // locking happens right away), so a decode glitch in it can't halt.
        let frames = Array(unlockedFrames[replayFrom...].dropLast())

        machine.lock(at: lockAt, provisionalWords: result.isProvisional ? AyahAligner.provisionalVerificationWordCount : 0)
        anchorWords = []
        previousSkeletons = []
        lastHalt = nil
        lastReportedError = nil
        displayMachine = nil
        shownFrontier = lockAt
        unlockedFrames = []

        var events: [Event] = [.identified(flatIndex: lockAt, provisional: result.isProvisional)]
        var replayed: [Event] = []
        for frame in frames {
            replayed += ingestLocked(words: frame.words, trailingSilence: frame.trailingSilence)
            if !machine.isLocked { break }
        }
        // Mistakes the reciter / decoder corrected during the replayed span
        // are history, not news.
        ledger.clearCandidates()
        if machine.halt == nil {
            replayed.removeAll { if case .halted = $0 { return true } else { return $0 == .resumed } }
        }
        events += replayed
        return events
    }

    private func ingestLocked(words: [ObservedWord], trailingSilence: Bool) -> [Event] {
        let skeletons = words.map(\.skeleton)
        let observed = AyahAligner.observedTail(transcript: skeletons, anchor: anchorWords)
        let previousTail = AyahAligner.observedTail(transcript: previousSkeletons, anchor: anchorWords)
        previousSkeletons = skeletons
        guard !observed.isEmpty else { return [] }
        let tailWords = Array(words.suffix(observed.count))
        let stable = HypothesisStabilizer.stableCount(current: observed, previous: previousTail, trailingSilence: trailingSilence)
        // Mistakes need a second decode's agreement (and a finished last
        // word). Correct words commit off the freshest single decode - but
        // never the final word: Whisper's guess at the last word's
        // harakah right at the audio edge leans canonical (it showed
        // "الأرضَ" where the reciter said "الأرضِ", then corrected itself
        // once more audio followed). A word is trusted once another word
        // has started after it, or the reciter paused, or two decodes agree.
        let settled = trailingSilence ? observed.count : min(stable, observed.count - 1)
        let commitable = trailingSilence ? observed.count : max(stable, observed.count - 1)
        let before = machine.frontier
        let outcome: RecitationStateMachine.Outcome
        if strictness.commitMatchesImmediately {
            outcome = machine.process(
                words: Array(tailWords.prefix(commitable)), pauseAfterLast: trailingSilence && commitable == observed.count,
                settledCount: min(settled, commitable), flat: database.flatWords
            )
        } else {
            guard stable > 0 else { return [] }
            outcome = machine.process(
                words: Array(tailWords.prefix(stable)), pauseAfterLast: trailingSilence && stable == observed.count,
                settledCount: trailingSilence || stable < observed.count ? stable : stable - 1, flat: database.flatWords
            )
        }

        if outcome.rejectProvisional {
            let rejected = database.flatWords[min(machine.start, database.flatWords.count - 1)].ayahIndex
            excludedAyahIndices.insert(rejected)
            machine.unlock()
            anchorWords = []
            previousSkeletons = []
            lastHalt = nil
            displayMachine = nil
            return [.reopened]
        }
        if case .locked = machine.phase { excludedAyahIndices = [] }

        if let last = outcome.lastConsumedIndex {
            anchorWords = Array((anchorWords + observed[0...last]).suffix(Self.anchorWordCount))
        }

        var display = machine
        if strictness.tentativeLastWord, machine.phase == .locked, machine.halt == nil, commitable < observed.count {
            _ = display.process(
                words: Array(tailWords[commitable...]), pauseAfterLast: false, settledCount: 0, flat: database.flatWords
            )
        }
        displayMachine = display

        var flagged = Set(outcome.errors.map(\.flatIndex))
        if machine.halt != nil { flagged.insert(machine.frontier) }
        ledger.tick(flagged: flagged)
        ledger.confirm(outcome.mistakesPassed)
        for error in outcome.errors { notes[error.flatIndex] = MistakeNote(reason: error.reason, heard: error.reason == .skippedWord ? "" : error.heard) }
        for index in outcome.mistakesPassed where notes[index] == nil { notes[index] = MistakeNote(reason: .skippedWord, heard: "") }

        var events: [Event] = []
        for index in before..<machine.frontier { events.append(.recited(flatIndex: index)) }
        if display.frontier > shownFrontier {
            for index in shownFrontier..<display.frontier { events.append(.shown(flatIndex: index)) }
            shownFrontier = display.frontier
        }
        for error in outcome.errors where error != lastReportedError {
            events.append(.halted(flatIndex: error.flatIndex, reason: error.reason, heard: error.heard))
            lastReportedError = error
        }
        if machine.halt == nil, lastHalt != nil { events.append(.resumed) }
        lastHalt = machine.halt
        return events
    }

    /// Transcript token after a word the reciter stopped on (see `ObservedWord.pauseAfter`).
    static let pauseToken = "|"

    /// The last `limit` words as a transcript, with `pauseToken` after the words at `pauseAfter`.
    static func transcript(words: [String], pauseAfter: Set<Int>, limit: Int = 40) -> String {
        words.indices.suffix(limit).flatMap { pauseAfter.contains($0) ? [words[$0], pauseToken] : [words[$0]] }
            .joined(separator: " ")
    }

    /// Words of a transcript as `ObservedWord`s: loops collapsed,
    /// muqatta'at letter names folded back to the written opener.
    static func observedWords(from transcript: String) -> [ObservedWord] {
        var raw: [String] = []
        var paused: Set<Int> = []
        for token in transcript.split(separator: " ") {
            if token == pauseToken { if !raw.isEmpty { paused.insert(raw.count - 1) } } else { raw.append(String(token)) }
        }
        let skeleton = raw.map(normalizeArabicSkeleton)
        let tashkeel = raw.map(normalizeGroundTruthTashkeel)
        let keep = HypothesisStabilizer.indicesAfterCollapsingLoops(skeleton).filter { !skeleton[$0].isEmpty }
        let kept = keep.map { ObservedWord(skeleton: skeleton[$0], tashkeel: tashkeel[$0], pauseAfter: paused.contains($0)) }
        let folded = MuqattaatFolding.fold(kept.map(\.skeleton))
        var out: [ObservedWord] = []
        var start = 0
        for (word, lastSource) in zip(folded.words, folded.lastSourceIndex) {
            if lastSource == start {
                out.append(kept[start])
            } else {
                // folded opener: no tashkeel to judge
                out.append(ObservedWord(skeleton: word, tashkeel: word, pauseAfter: kept[lastSource].pauseAfter))
            }
            start = lastSource + 1
        }
        return out
    }
}
