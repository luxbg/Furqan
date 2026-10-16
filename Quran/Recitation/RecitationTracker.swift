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
    private static let anchorWordCount = 3
    private static let basmala = ["بسم", "الله", "الرحمن", "الرحيم"]

    var strictness = RecitationStrictness() {
        didSet { machine.strictness = strictness }
    }

    init(database: QuranDatabase) {
        self.database = database
    }

    var isLocked: Bool { machine.isLocked }

    func reset() {
        machine = RecitationStateMachine()
        machine.strictness = strictness
        anchorWords = []
        previousSkeletons = []
        excludedAyahIndices = []
        lastHalt = nil
        lastReportedError = nil
        displayMachine = nil
        shownFrontier = 0
    }

    func snapshot() -> RecitationProgressSnapshot {
        RecitationProgressTracker.snapshot(machine: displayMachine ?? machine, database: database)
    }

    /// Feeds one fresh full re-decode of the rolling audio window.
    func ingest(transcript: String, trailingSilence: Bool, currentPages: ClosedRange<Int>? = nil) -> [Event] {
        let words = Self.observedWords(from: transcript)
        let skeletons = words.map(\.skeleton)

        guard machine.isLocked else {
            var tail = Array(skeletons.suffix(25))
            // A spoken basmala isn't part of any surah's own text.
            if tail.count > 4, Array(tail.prefix(4)) == Self.basmala { tail.removeFirst(4) }
            previousSkeletons = skeletons
            guard let result = AyahAligner.identifyAyah(
                tailWords: tail, database: database, currentPages: currentPages, excluding: excludedAyahIndices
            ) else { return [] }
            machine.lock(
                at: result.flatPosition,
                provisionalWords: result.isProvisional ? AyahAligner.provisionalVerificationWordCount : 0
            )
            anchorWords = []
            previousSkeletons = []
            lastHalt = nil
            displayMachine = nil
            shownFrontier = result.flatPosition
            return [.identified(flatIndex: result.flatPosition, provisional: result.isProvisional)]
        }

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

    /// Words of a transcript as `ObservedWord`s: loops collapsed,
    /// muqatta'at letter names folded back to the written opener.
    static func observedWords(from transcript: String) -> [ObservedWord] {
        let raw = transcript.split(separator: " ").map(String.init)
        let skeleton = raw.map(normalizeArabicSkeleton)
        let tashkeel = raw.map(normalizeGroundTruthTashkeel)
        let keep = HypothesisStabilizer.indicesAfterCollapsingLoops(skeleton).filter { !skeleton[$0].isEmpty }
        let kept = keep.map { ObservedWord(skeleton: skeleton[$0], tashkeel: tashkeel[$0]) }
        let folded = MuqattaatFolding.fold(kept.map(\.skeleton))
        var out: [ObservedWord] = []
        var start = 0
        for (word, lastSource) in zip(folded.words, folded.lastSourceIndex) {
            if lastSource == start {
                out.append(kept[start])
            } else {
                out.append(ObservedWord(skeleton: word, tashkeel: word)) // folded opener: no tashkeel to judge
            }
            start = lastSource + 1
        }
        return out
    }
}
