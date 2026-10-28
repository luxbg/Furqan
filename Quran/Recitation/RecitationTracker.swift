import Foundation

/// ASR-words-in, events-out core of live recitation: identification, then word-by-word tracking (`TrackState`).
/// No mic/ASR/UI - `RecitationSession` drives it from live audio, tests and the replay harness from recorded or
/// synthetic words, so both exercise the identical logic.
///
/// Two folds over the heard words: `state` over settled words only (they never change, so every verdict there is
/// final - mistakes are only ever counted here), and a display copy continued over the still-open words that only
/// takes correct moves, so a right word shows as soon as one decode has it.
nonisolated final class RecitationTracker {
    enum Event: Equatable {
        case identified(flatIndex: Int)
        /// Frontier word `flatIndex` was reached (revealed for good).
        case recited(flatIndex: Int)
        /// A word was counted wrong.
        case mistake(flatIndex: Int, reason: HaltReason, heard: String)
        /// A strict-mode halt cleared (the frontier word was recited correctly).
        case resumed
        /// Word `flatIndex` first became visible - possibly tentatively, before `.recited` confirms it. Latency is
        /// measured on this.
        case shown(flatIndex: Int)
    }

    let database: QuranDatabase
    private(set) var state = TrackState()
    private var display: TrackState?
    private var stream = RecitationWordStream()
    /// Settled words, as observed words (append-only).
    private var words: [ObservedWord] = []
    private var convertedSettled = 0
    /// Settled words already folded into `state`.
    private var consumed = 0
    /// First word identification still looks at.
    private var identifyFrom = 0
    private var dismissed: Set<Int> = []
    private var shownFrontier = 0
    private lazy var textIndex = QuranTextIndex(flat: database.flatWords)

    /// Words identification aligns at most (the most recent ones).
    private static let identificationTail = 25

    var strictness = RecitationStrictness() {
        didSet { state.strictness = strictness }
    }

    init(database: QuranDatabase) {
        self.database = database
    }

    var isLocked: Bool { state.isLocked }

    /// The reciter overruled a counted mistake (the ASR misheard): uncount it for the session. On the word strict
    /// mode is halted at, that also takes the word as recited and moves on.
    func dismissMistake(flatIndex: Int) {
        dismissed.insert(flatIndex)
        if state.halt != nil, flatIndex == state.frontier {
            state.acceptHalted()
            display = nil
        }
    }

    func snapshot() -> RecitationProgressSnapshot {
        let shown = display ?? state
        let notes = state.marks.compactMapValues { if case .wrong(let note) = $0 { note } else { nil } }
        return RecitationProgressTracker.snapshot(
            state: shown, database: database, mistakes: state.wrongIndices.subtracting(dismissed),
            attempted: max(state.attempted, shown.attempted), notes: notes
        )
    }

    /// Feeds one ASR poll. `trailingSilence` may add the session's own raw-audio silence to the front end's.
    func ingest(_ update: CausalStreamingASR.Update, trailingSilence: Bool, currentPages: ClosedRange<Int>? = nil) -> [Event] {
        let output = stream.update(
            words: update.committed + update.preview, pauseAfter: update.pauseAfter, waqf: update.waqf, settled: update.settled,
            trailingSilence: trailingSilence
        )
        return ingest(output, currentPages: currentPages)
    }

    /// Feeds a front end that reports its current words (the last few may still change).
    func ingest(words: [String], pauseAfter: Set<Int>, trailingSilence: Bool, currentPages: ClosedRange<Int>? = nil) -> [Event] {
        ingest(stream.update(words: words, pauseAfter: pauseAfter, trailingSilence: trailingSilence), currentPages: currentPages)
    }

    /// Same, from a transcript string with `pauseToken` after stopped-on words.
    func ingest(transcript: String, trailingSilence: Bool, currentPages: ClosedRange<Int>? = nil) -> [Event] {
        var raw: [String] = []
        var paused: Set<Int> = []
        for token in transcript.split(separator: " ") {
            if token == Self.pauseToken { if !raw.isEmpty { paused.insert(raw.count - 1) } } else { raw.append(String(token)) }
        }
        return ingest(words: raw, pauseAfter: paused, trailingSilence: trailingSilence, currentPages: currentPages)
    }

    func ingest(_ output: ASROutput, currentPages: ClosedRange<Int>? = nil) -> [Event] {
        for word in output.settled.dropFirst(convertedSettled) { append(word, to: &words) }
        convertedSettled = output.settled.count
        var open: [ObservedWord] = []
        for word in output.open { append(word, to: &open) }
        let end = output.trailingSilence && open.isEmpty

        var events: [Event] = []
        if !state.isLocked {
            guard let at = identify(open: open, currentPages: currentPages) else { return [] }
            events.append(.identified(flatIndex: at))
            shownFrontier = at
        }

        let before = state
        let flat = database.flatWords
        var steps = 0
        while consumed < words.count, steps < 10_000 {
            steps += 1
            guard case .move(let move) = state.decide(words, at: consumed, end: end, flat: flat, index: textIndex) else { break }
            consumed += state.apply(move, flat: flat)
        }

        var shown = state
        let all = words + open
        var i = consumed
        while i < all.count, steps < 20_000 {
            steps += 1
            guard case .move(let move) = shown.decide(all, at: i, end: true, flat: flat, index: textIndex), !move.isMistake else { break }
            i += shown.apply(move, flat: flat)
        }
        display = shown

        for index in before.frontier..<max(before.frontier, state.frontier) { events.append(.recited(flatIndex: index)) }
        if shown.frontier > shownFrontier {
            for index in shownFrontier..<shown.frontier { events.append(.shown(flatIndex: index)) }
            shownFrontier = shown.frontier
        }
        for (index, mark) in state.marks.sorted(by: { $0.key < $1.key }) where before.marks[index]?.isWrong != true {
            if case .wrong(let note) = mark { events.append(.mistake(flatIndex: index, reason: note.reason, heard: note.heard)) }
        }
        if before.halt != nil, state.halt == nil { events.append(.resumed) }
        return events
    }

    private func append(_ word: ASRWord, to list: inout [ObservedWord]) {
        let observed = ObservedWord(text: word.text, pauseAfter: word.pauseAfter, waqf: word.waqf)
        if observed.skeleton.isEmpty {
            // punctuation / a stray mark: keep its pause on the word before
            if word.pauseAfter, !list.isEmpty { list[list.count - 1].pauseAfter = true }
            return
        }
        list.append(observed)
    }

    /// Locks once the heard words point at exactly one place (biased to the visible pages); returns its flat index.
    /// Words before the aligned start (noise, isti'adha, basmala) are skipped; the rest are tracked from the lock on,
    /// mistakes included.
    private func identify(open: [ObservedWord], currentPages: ClosedRange<Int>?) -> Int? {
        let pool = Array(words[identifyFrom...]) + open
        var lead = 0
        phrases: while lead < pool.count {
            for phrase in WordJudge.Phrase.allCases {
                if case .length(let n) = WordJudge.phrase(phrase, in: pool, at: lead, end: true) {
                    lead += n
                    continue phrases
                }
            }
            break
        }
        let tailStart = max(lead, pool.count - Self.identificationTail)
        let folded = MuqattaatFolding.fold(pool[tailStart...].map(\.skeleton))
        guard let found = AyahAligner.locate(tailWords: folded.words, database: database, currentPages: currentPages) else {
            // Keep identification to recent words: a long unidentified stretch is noise.
            if words.count - identifyFrom > Self.identificationTail * 2 { identifyFrom = words.count - Self.identificationTail }
            return nil
        }
        let firstSource = found.observedIndex == 0 ? 0 : folded.lastSourceIndex[found.observedIndex - 1] + 1
        state = TrackState()
        state.strictness = strictness
        state.lock(at: found.flatPosition)
        consumed = identifyFrom + tailStart + firstSource
        return found.flatPosition
    }

    /// Transcript token after a word the reciter stopped on.
    static let pauseToken = "|"

    /// The last `limit` words as a transcript, with `pauseToken` after the words at `pauseAfter`. Fed back to
    /// `ingest(transcript:)` it must not be cut: word positions have to stay put.
    static func transcript(words: [String], pauseAfter: Set<Int>, limit: Int = .max) -> String {
        words.indices.suffix(limit).flatMap { pauseAfter.contains($0) ? [words[$0], pauseToken] : [words[$0]] }
            .joined(separator: " ")
    }
}
