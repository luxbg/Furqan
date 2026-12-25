import Foundation

/// `end` is nil while still silent (already >= minSilence).
nonisolated struct SilenceEvent: Equatable {
    var start: Sample
    var end: Sample?
}

nonisolated enum WordStatus: Equatable {
    case hidden, shown, pending, correct, correctAfterMistake, mistakeLive, mistakeCommitted
    /// Shown by the hint key (#44): counts as a mistake whether or not it is then recited.
    case hinted
}

nonisolated enum TrackerPhase: Equatable {
    case locating, tracking, finished
}

/// What a wrong word does to the cursor. `strict` waits on it until the right word is said; `standard` marks it red and
/// moves on to the next word (the user may ignore the warning). `strict` is the tracker as it always was.
nonisolated enum StrictnessLevel: String, CaseIterable {
    case strict, standard
}

nonisolated struct TrackerConfig: Equatable {
    var strictness = StrictnessLevel.strict
    var minSilenceMs = 100
    var stopTolMs = 150
    var floorPercentile = 10
    var floorWindowMs = 5_000
    var floorClampDb: Float = -75
    var enterDb: Float = 6
    var exitDb: Float = 9
    var dedupeTolMs = 120
    var lockMinWords = 3
    var minWordConfidence: Float = 0
    /// Red waits for the last word to be decidable (see `stopDecidable`) instead of showing on a guess.
    var holdLastRed = false
    /// A live red shows only after it has stayed red this long: a word still being spoken can clear in the next decode.
    var liveRedHold: Sample = 0
    var whitelist: [LetterConfusion] = []

    /// Tuned on the E2E fixtures (TrackerE2ETests). Bounds pinned in `testLiveConfidenceCutBounds`: the cut must sit below the
    /// lowest real word seen live (0.349, ep2; ep3 min 0.40 on the user's recordings) and above any noise word (none on ep3).
    /// A tail word's next update comes a 300 ms block later, so a shorter tolerance judges words still being decoded.
    static let live: TrackerConfig = {
        var config = TrackerConfig()
        config.minWordConfidence = 0.30
        config.stopTolMs = 450
        config.holdLastRed = true
        config.liveRedHold = 4_800
        return config
    }()
}

/// One reference word, with both Tanzil spellings.
nonisolated struct RefWord: Equatable {
    var plain: String
    var alt: String
    var ayahIndex: Int
    var surah = 0
}

/// The whole-Quran word stream the tracker reads, parsed once. Shareable across trackers.
nonisolated final class TrackerReference {
    let words: [RefWord]
    fileprivate let forms: [[[LetterCluster]]]
    /// Word i and i+1 said as one merged word (أَنْ لَا → أَلَّا), for the pairs where the nun is assimilated; empty for the rest.
    fileprivate let merged: [[[LetterCluster]]]
    fileprivate let keys: [Int32]
    fileprivate let keyIDs: [String: Int32]

    init(words: [RefWord]) {
        self.words = words
        // A word written with its nun merged into the next letter (أَلَّا, مِمَّا, فَإِلَّمْ) is also said, and transcribed, as two words.
        forms = words.map {
            let base = $0.plain == $0.alt ? ArabicMatch.forms($0.plain) : ArabicMatch.forms($0.plain) + ArabicMatch.forms($0.alt)
            return base + base.compactMap(ArabicMatch.unmerged)
        }
        merged = words.indices.map { i in
            guard i + 1 < words.count, words[i].surah == words[i + 1].surah, words[i].ayahIndex == words[i + 1].ayahIndex else { return [] }
            return ArabicMatch.merged(ArabicMatch.parse(words[i].plain), ArabicMatch.parse(words[i + 1].plain)).map { [$0] } ?? []
        }
        var ids: [String: Int32] = [:]
        keys = forms.map { form in
            let key = ArabicMatch.letterKey(form[0])
            if let id = ids[key] { return id }
            let id = Int32(ids.count)
            ids[key] = id
            return id
        }
        keyIDs = ids
    }

    convenience init(database: QuranDatabase) {
        self.init(words: database.flatWords.map { RefWord(plain: $0.rawWord, alt: $0.rawWordAlt, ayahIndex: $0.ayahIndex, surah: $0.surah) })
    }
}

nonisolated struct Attempt: Equatable {
    var flat: Int
    var heard: String
    var start: Sample
    var end: Sample
}

/// The immutable layer. Two runs with the same final words have equal `CommittedState`s.
nonisolated struct CommittedState: Equatable {
    var bound = 0
    var cursor = 0
    var revealed: Set<Int> = []
    var mistakeWords: Set<Int> = []
    var attempts: [Attempt] = []
    var endSample: Sample = 0
    /// Flat index -> sample (16 kHz, session start) at which the word was first committed: the start of the ASR word that
    /// resolved it, or the clock at the Reveal press. Skipped words share the resolving word's time. Write-only for
    /// scoring: nothing reads it back.
    var offsets: [Int: Sample] = [:]
}

nonisolated struct TrackerSnapshot: Equatable {
    var phase = TrackerPhase.locating
    /// The level this session runs at: Standard draws a wrong word red at once, Strict hides it under an underline.
    var strictness = StrictnessLevel.strict
    /// Start of the ayah the session began from; nil while locating.
    var bound: Int?
    /// Next expected word, committed + tail; nil while locating.
    var cursor: Int?
    var committed = CommittedState()
    /// The word being recited: the last one revealed by reciting, or where a repeat has got to. Nil when that word
    /// isn't plainly correct (red words keep their colour), and once finished.
    var currentWord: Int?
    /// Non-default statuses by flat index; read through `status(of:)`.
    var statuses: [Int: WordStatus] = [:]
    /// What was heard for each red word, committed or not yet (a live mistake has no committed attempt).
    var liveAttempts: [Attempt] = []
    /// Every committed word the recognizer heard, in order, with the last word of the reference it settled (right or wrong) or
    /// was a wrong try at; -1 for the rest (repeats, right retries, word starts), so a mistake's red never lands on them.
    var heard: [Attempt] = []

    /// Locating: `hidden`. Tracking: `shown` before the bound and for head words, `hidden` for untouched words.
    /// Finished: never `hidden` or a mistake status: untouched words are `shown`, red words are `correctAfterMistake`.
    func status(of flat: Int) -> WordStatus {
        if let status = statuses[flat] { return status }
        if phase == .finished { return .shown }
        if let bound, flat < bound { return .shown }
        return .hidden
    }

    /// Clean revealed words / attempted words (revealed ∪ mistakes), committed layer. 0 when nothing was attempted.
    var accuracy: Double {
        let attempted = committed.revealed.union(committed.mistakeWords).count
        return attempted == 0 ? 0 : Double(committed.revealed.subtracting(committed.mistakeWords).count) / Double(attempted)
    }
    var mistakeCount: Int { committed.mistakeWords.count }
}

/// Pure and deterministic: the same events always give the same snapshot.
///
/// Two layers: `committed` is immutable, and `live` is a copy replayed over the unstable tail on every update. Reveals
/// are sticky: once a word was revealed it stays so, whatever later revisions say about it.
nonisolated struct RecitationTracker {
    /// One ASR word. `ordinal` is its running position, counted before the confidence filter so a flipping confidence
    /// doesn't shift it. Sticky reveals key on it because word times are quantised and can be equal.
    private struct Item {
        var word: ASRWord
        var ordinal: Int
        var isFinal: Bool
    }

    private struct State {
        var cursor = 0
        var repeatPtr: Int?
        var revealed: Set<Int> = []
        var mistakeWords: Set<Int> = []
        var attempts: [Attempt] = []
        var pending: Int?
        /// Standard only: the word just marked red and passed over, while a retry of it still counts.
        var lastRed: Int?
        /// Standard: wrong tokens already absorbed as further tries at `lastRed` (one is allowed).
        var extraTries = 0
        var sticky: [Int: Int] = [:]    // ASR word ordinal -> flat index it revealed
        /// The last heard token ended in a letter that is really the first of the cursor word: the next token may start without it.
        var glued: LetterCluster?
        var preamble: ArraySlice<[LetterCluster]>?  // rest of the isti'adha/basmala being recited
    }

    private static let istiadha = ["أَعُوذُ", "بِاللَّهِ", "مِنَ", "الشَّيْطَانِ", "الرَّجِيمِ"].map(ArabicMatch.parse)
    // Spelled without the dagger alef; heard words are compared with theirs dropped.
    private static let basmala = ["بِسْمِ", "اللَّهِ", "الرَّحْمَنِ", "الرَّحِيمِ"].map(ArabicMatch.parse)

    private let reference: TrackerReference
    private let config: TrackerConfig
    private var phase = TrackerPhase.locating
    private var bound = 0
    private var firstRecited = 0
    private var committed = State()
    private var live = State()
    private var endSample: Sample = 0
    private var offsets: [Int: Sample] = [:]
    private var heardLog: [Attempt] = []
    private var lastCommitted: ASRWord?
    private var lastCommittedWindow = 0
    private var tail: [Item] = []
    private var lockBuffer: [Item] = []
    private var committedOrdinal = 0
    private var lockOrdinal = 0
    private var silences: [SilenceEvent] = []
    private var stopLabel: [Int: Bool] = [:]
    /// Every word a layer ever revealed, committed or not.
    private var stuck: Set<Int> = []
    /// Words shown by the hint key. Scored as mistakes in the snapshot only: matching never reads them.
    private var hinted: Set<Int> = []
    /// When each live-only red word first turned red. A red still being spoken can clear in the next decode, so it shows after a block.
    private var redSince: [Int: Sample] = [:]
    private var lastWindowID = 0
    private var lastWindowSet = false
    private var now: Sample = 0
    /// `end()` was called: the last word counts as a stop.
    private var ending = false

    init(reference: TrackerReference, config: TrackerConfig = TrackerConfig()) {
        self.reference = reference
        self.config = config
    }

    private static let decodeBlock: Sample = 4_800
    private var minSilence: Sample { config.minSilenceMs * 16 }
    private var stopTol: Sample { config.stopTolMs * 16 }
    private var dedupeTol: Sample { config.dedupeTolMs * 16 }

    // MARK: Events

    mutating func asr(_ update: ASRUpdate) {
        guard phase != .finished else { return }
        TrackLog.log("[asr] now \(TrackLog.seconds(now)) win \(update.windowID)@\(TrackLog.seconds(update.windowStart)) final[\(TrackLog.words(update.final))] tentative[\(TrackLog.words(update.tentative))]")
        if lastWindowSet, update.windowID != lastWindowID {
            promote(handoverBefore: update.windowStart)
        }
        lastWindowID = update.windowID
        lastWindowSet = true

        let held = tail.filter(\.isFinal)
        var ordinal = committedOrdinal + held.count
        var kept: [Item] = []
        for (word, isFinal) in update.final.map({ ($0, true) }) + update.tentative.map({ ($0, false) }) {
            if isOverlap(word, first: kept.isEmpty && held.isEmpty, windowID: update.windowID) {
                TrackLog.log("[track] dropped overlap «\(word.text)» \(TrackLog.seconds(word.start)) (already heard, endSample \(TrackLog.seconds(endSample)))")
                continue
            }
            kept.append(Item(word: word, ordinal: ordinal, isFinal: isFinal))
            ordinal += 1
        }
        tail = held + kept
        settle()
    }

    mutating func silence(_ event: SilenceEvent) {
        guard phase != .finished else { return }
        silences.removeAll { $0.start == event.start }
        silences.append(event)
        now = max(now, event.end ?? event.start + minSilence)
        settle()
    }

    mutating func clock(_ now: Sample) {
        guard phase != .finished else { return }
        self.now = now
        replay()
    }

    /// The hint key showed `flat` (#44): it counts as a mistake. Matching is untouched; the reciter still says the word.
    mutating func hint(_ flat: Int) {
        guard phase == .tracking, flat >= bound, flat < reference.words.count,
              !committed.revealed.union(stuck).union(live.revealed).contains(flat) else { return }
        hinted.insert(flat)
        offsets[flat] = offsets[flat] ?? now
    }

    mutating func end() {
        guard phase != .finished else { return }
        ending = true
        tail = tail.map { Item(word: $0.word, ordinal: $0.ordinal, isFinal: true) }
        settle()
        if phase == .locating { lockBuffer = [] }
        committed.revealed.formUnion(stuck)
        live = committed
        phase = .finished
    }

    var snapshot: TrackerSnapshot {
        var out = TrackerSnapshot()
        out.phase = phase
        out.strictness = config.strictness
        guard phase != .locating else { return out }
        out.bound = bound
        out.committed = CommittedState(bound: bound, cursor: committed.cursor, revealed: committed.revealed,
                                       mistakeWords: committed.mistakeWords.union(hinted), attempts: committed.attempts, endSample: endSample, offsets: offsets)
        var cursor = live.cursor
        while stuck.contains(cursor) { cursor += 1 }
        out.cursor = cursor

        var statuses: [Int: WordStatus] = [:]
        for head in bound..<firstRecited { statuses[head] = .shown }
        let confirmed = live.mistakeWords.filter { redSince[$0].map { now - $0 >= config.liveRedHold } ?? true }
        let red = committed.mistakeWords.union(confirmed)
        let revealed = committed.revealed.union(stuck).union(live.revealed)
        if let pending = live.pending, phase == .tracking { statuses[pending] = .pending }
        for flat in red { statuses[flat] = committed.mistakeWords.contains(flat) ? .mistakeCommitted : .mistakeLive }
        for flat in revealed { statuses[flat] = committed.mistakeWords.contains(flat) ? .correctAfterMistake : .correct }
        if phase == .finished {
            for flat in red { statuses[flat] = .correctAfterMistake }
        }
        for flat in hinted { statuses[flat] = .hinted }
        out.statuses = statuses
        out.liveAttempts = live.attempts
        out.heard = heardLog
        if phase == .tracking {
            let repeating = live.repeatPtr.flatMap { $0 < cursor ? $0 - 1 : nil }
            let current = repeating ?? cursor - 1
            if statuses[current] == .correct { out.currentWord = current }
        }
        return out
    }

    // MARK: Update loop

    /// Already heard: the previous window's overlap, or the word just committed.
    private func isOverlap(_ word: ASRWord, first: Bool, windowID: Int) -> Bool {
        if word.start < endSample - dedupeTol { return true }
        guard let last = lastCommitted else { return false }
        if word.text == last.text, word.start == last.start { return true }
        // Only at a join: within a window a word really can start like the one before it (مِنْهَا مِنْ).
        return first && lastCommittedWindow != windowID && word.start <= last.end + dedupeTol
            && ArabicMatch.isFragment(ArabicMatch.parse(word.text), of: ArabicMatch.parse(last.text))
    }

    /// Promote what is final, find the lock if needed, replay the tail.
    private mutating func settle() {
        promote()
        if phase == .locating { scan() }
        if phase == .tracking { replay() }
    }

    /// Tail words that count. The rest keep their ordinal and do nothing else: low confidence, no letters at all, or
    /// before the first recited word (the ASR will re-send those).
    private func kept(_ items: [Item]) -> [Item] {
        items.filter { $0.ordinal >= lockOrdinal && $0.word.confidence >= config.minWordConfidence && !ArabicMatch.parse($0.word.text).isEmpty }
    }

    private func stopDecidable(_ words: [Item], _ i: Int) -> Bool {
        i + 1 < words.count || isStop(words, i) || ending || now > words[i].word.end + stopTol + minSilence
    }

    /// A silence follows word i: a word first decoded after speech resumed can't belong before the silence.
    private func isStop(_ words: [Item], _ i: Int) -> Bool {
        if ending, i == words.count - 1 { return true }
        let start = words[i].word.start
        let next = i + 1 < words.count ? words[i + 1].word.start : nil
        return silences.contains { s in
            let end = s.end ?? max(now, s.start + minSilence)
            guard end - s.start >= minSilence, start <= end else { return false }
            return next.map { $0 > end } ?? true
        }
    }

    /// Moves the longest decidable final prefix of the tail to committed (or, while locating, to the lock buffer).
    private mutating func promote() {
        while let first = tail.first, first.isFinal {
            let words = kept(tail)
            let isKept = words.first?.ordinal == first.ordinal
            guard !isKept || stopDecidable(words, 0) else { return }
            commit(first, isKept: isKept)
        }
    }

    /// Handover: words ending before the new window's start are final.
    private mutating func promote(handoverBefore start: Sample) {
        while let first = tail.first, first.word.end < start {
            commit(first, isKept: kept(tail).first?.ordinal == first.ordinal)
        }
    }

    private mutating func commit(_ item: Item, isKept: Bool) {
        if !isKept {
            TrackLog.log("[track] ignored «\(item.word.text)» \(TrackLog.seconds(item.word.start)) c\(String(format: "%.2f", item.word.confidence)): \(ignoreReason(item))")
        }
        if isKept, phase == .tracking {
            let words = kept(tail)
            var s = committed
            step(&s, words, 0, isLast: false)
            TrackLog.log("[track] commit «\(item.word.text)» \(TrackLog.seconds(item.word.start)): \(describe(committed, s))")
            stamp(s, over: committed, at: item.word.start)
            logHeard(item.word, s, over: committed)
            committed = s
            stuck.formUnion(s.revealed)
        } else if isKept {
            lockBuffer.append(item)
        }
        tail.removeFirst()
        committedOrdinal = item.ordinal + 1
        if isKept {
            endSample = max(endSample, item.word.end)
            lastCommitted = item.word
            lastCommittedWindow = lastWindowID
        }
    }

    private mutating func logHeard(_ word: ASRWord, _ new: State, over old: State) {
        let settled = new.revealed.union(new.mistakeWords).subtracting(old.revealed).subtracting(old.mistakeWords).max()
        let wrongTry = new.attempts.count > old.attempts.count ? new.attempts.last?.flat : nil
        heardLog.append(Attempt(flat: settled ?? wrongTry ?? -1, heard: word.text, start: word.start, end: word.end))
    }

    private func ignoreReason(_ item: Item) -> String {
        if item.ordinal < lockOrdinal { return "before first recited word" }
        if item.word.confidence < config.minWordConfidence { return "confidence below \(String(format: "%.2f", config.minWordConfidence))" }
        return "no letters"
    }

    private func describe(_ old: State, _ new: State) -> String {
        let name = { (f: Int) in reference.words[f].plain }
        let matched = new.revealed.subtracting(old.revealed).sorted()
        let red = new.mistakeWords.subtracting(old.mistakeWords).sorted()
        var parts = ["cursor \(old.cursor)->\(new.cursor)"]
        if !matched.isEmpty { parts.append("revealed \(matched.map(name))") }
        if new.cursor > old.cursor + matched.count + red.count { parts.append("SKIPPED \((old.cursor..<new.cursor).filter { !matched.contains($0) && !new.revealed.contains($0) }.map(name))") }
        if !red.isEmpty { parts.append("MISTAKE \(red.map(name))") }
        if matched.isEmpty && red.isEmpty { parts.append("no effect (repeat/fragment/preamble/pending) expecting «\(new.cursor < reference.words.count ? name(new.cursor) : "-")»") }
        return parts.joined(separator: ", ")
    }

    /// Words `new` revealed or marked wrong beyond `old` are timed at `sample`. First stamp wins: a word marked wrong and read
    /// correctly later keeps the time of the wrong attempt (that is where the mistake is in the recording). Every word that entered
    /// `revealed` or `mistakeWords` in this step gets the time, jumped-over words included; a word that is in neither (a cursor jump
    /// in the sticky-revision branch that exposes no state change) has no offset, and the UI then has no time for it.
    /// shortcut: the union and subtractions are O(session) per committed word, on the recognition thread (not the audio thread); fine
    /// for a session of a few thousand words, diff the two sets' new members only if profiling ever shows it.
    private mutating func stamp(_ new: State, over old: State, at sample: Sample) {
        for flat in new.revealed.union(new.mistakeWords).subtracting(old.revealed).subtracting(old.mistakeWords) where offsets[flat] == nil {
            offsets[flat] = sample
        }
    }

    /// `live = committed`, then the tail again. The UI renders the result, so errors show at once and vanish if the
    /// ASR corrects itself; reveals persist through `sticky`.
    private mutating func replay() {
        guard phase == .tracking else { return }
        var s = committed
        let words = kept(tail)
        for i in words.indices {
            let provisional = i == words.count - 1 && !stopDecidable(words, i)
            step(&s, words, i, isLast: provisional)
        }
        if TrackLog.enabled, s.cursor != live.cursor || s.pending != live.pending || s.mistakeWords != live.mistakeWords {
            TrackLog.log("[track] live now \(TrackLog.seconds(now)): \(describe(committed, s)) pending \(s.pending.map { reference.words[$0].plain } ?? "-") tail[\(words.map(\.word.text).joined(separator: " "))]")
        }
        let liveRed = s.mistakeWords.subtracting(committed.mistakeWords)
        redSince = redSince.filter { liveRed.contains($0.key) }
        for flat in liveRed where redSince[flat] == nil { redSince[flat] = now }
        live = s
        committed.sticky = s.sticky
        stuck.formUnion(s.revealed)
    }

    // MARK: Step

    private func refs(_ flat: Int) -> [[LetterCluster]] { reference.forms[flat] }

    private func judge(_ heard: [LetterCluster], _ flat: Int, stop: Bool, isLast: Bool) -> CompareResult {
        let mode: CompareMode = stop ? .stop : (isLast ? .provisionalEnd : .connected)
        return ArabicMatch.compare(heard, refs: refs(flat), mode: mode, whitelist: config.whitelist)
    }

    private func sameLetters(_ heard: [LetterCluster], _ flat: Int) -> Bool {
        refs(flat).contains { ArabicMatch.sameLetters(heard, $0, whitelist: config.whitelist) }
    }

    private func isFragment(_ heard: [LetterCluster], _ flat: Int) -> Bool {
        refs(flat).contains { ArabicMatch.isFragment(heard, of: $0, whitelist: config.whitelist) }
    }

    /// `head`, glued before the word `flat`, is no mistake: the start of that word, the word itself said twice, or the word before it.
    private func isRestart(_ head: [LetterCluster], of flat: Int) -> Bool {
        isFragment(head, flat) || judge(head, flat, stop: true, isLast: false) == .correct || (flat > bound && sameLetters(head, flat - 1))
    }

    /// `w` ends in the whole word `flat`, after letters that are neither a restart of it nor one of the next words (a skip).
    private func hasWrongStart(_ w: [LetterCluster], _ flat: Int, stop: Bool, isLast: Bool) -> Bool {
        let ahead = (1...3).map { flat + $0 }.filter { $0 < reference.words.count }
        return (1..<w.count).contains { k in
            let head = Array(w[..<k])
            return !isRestart(head, of: flat) && !ahead.contains { sameLetters(head, $0) }
                && judge(Array(w[k...]), flat, stop: stop, isLast: isLast) == .correct
        }
    }

    private func reveal(_ s: inout State, ordinal: Int) {
        s.revealed.insert(s.cursor)
        s.sticky[ordinal] = s.cursor
        s.cursor += 1
        s.repeatPtr = nil
        s.pending = nil
        s.lastRed = nil
    }

    /// Red on the cursor word; in standard the cursor then moves past it. One further wrong token right after is another
    /// attempt on that same word (a garbled duplicate), not a new mistake; after that every wrong token reds the next word,
    /// so the cursor never stalls behind a run of wrong words.
    private func red(_ s: inout State, _ item: Item) {
        if config.strictness == .standard, let r = s.lastRed, r == s.cursor - 1, s.extraTries < 1 {
            let word = item.word
            s.attempts.append(Attempt(flat: r, heard: word.text, start: word.start, end: word.end))
            s.extraTries += 1
            return
        }
        markRed(&s, item)
    }

    private func markRed(_ s: inout State, _ item: Item) {
        let word = item.word
        s.mistakeWords.insert(s.cursor)
        s.attempts.append(Attempt(flat: s.cursor, heard: word.text, start: word.start, end: word.end))
        if config.strictness == .standard {
            s.lastRed = s.cursor
            s.extraTries = 0
            s.cursor += 1
            s.repeatPtr = nil
        }
    }

    /// Standard: the token retries the word just passed over (that word is revealed, the cursor stays). True when handled.
    private func standardRetry(_ s: inout State, _ w: [LetterCluster], _ item: Item, stop: Bool, isLast: Bool) -> Bool {
        // The word just passed over, then up to two red words before it: a garbled attempt can leave extra red words after it.
        let reds = ([s.lastRed].compactMap { $0 } + (1...3).map { s.cursor - $0 }.filter { $0 >= 0 && s.mistakeWords.contains($0) && !s.revealed.contains($0) })
        for r in reds where r < s.cursor {
            let ahead = (0..<3).map { s.cursor + $0 }.filter { $0 < reference.words.count }
            for k in 0..<w.count {
                if k > 0, ahead.contains(where: { sameLetters(Array(w[..<k]), $0) }) { continue }  // the prefix is a later word: a skip
                let rest = Array(w[k...])
                switch judge(rest, r, stop: stop, isLast: isLast) {
                case .correct:
                    s.revealed.insert(r)
                    s.sticky[item.ordinal] = r
                    if r == s.lastRed { s.lastRed = nil }
                    return true
                case .pending:
                    s.pending = s.cursor
                    return true
                case .mistake:
                    break
                }
            }
        }
        return false
    }

    /// Standard: the token is one of the next three words, so the words before it were skipped: they go red and the heard
    /// word is revealed. One word ahead is taken on the token alone; two or three need the next token to be the word after
    /// it, so a common word cannot pull the cursor away. The first skipped word logs the heard token as its attempt.
    private mutating func standardSkip(_ s: inout State, _ words: [Item], _ i: Int, _ w: [LetterCluster], stop: Bool, isLast: Bool) -> Bool {
        let item = words[i]
        for k in 1...3 where s.cursor + k < reference.words.count {
            let target = s.cursor + k
            if k > 1 {
                guard i + 1 < words.count, target + 1 < reference.words.count,
                      sameLetters(ArabicMatch.parse(words[i + 1].word.text), target + 1) else { continue }
            }
            let label = stop || stopLabel[target] == true
            switch judge(w, target, stop: label, isLast: isLast) {
            case .correct:
                markRed(&s, item)  // the first skipped word; the cursor is one on
                for _ in 1..<k { s.mistakeWords.insert(s.cursor); s.cursor += 1 }
                if k > 1 { s.lastRed = nil }
                if label { stopLabel[s.cursor] = true }
                reveal(&s, ordinal: item.ordinal)
                return true
            case .pending:
                if k == 1 { s.pending = s.cursor; return true }
            case .mistake:
                break
            }
        }
        return false
    }

    /// First match wins. See docs/tracking-engine.md, Matching.
    private mutating func step(_ s: inout State, _ words: [Item], _ i: Int, isLast: Bool) {
        let item = words[i]
        s.pending = nil
        let w = ArabicMatch.parse(item.word.text)
        let ref = reference.words
        var stop = isStop(words, i)

        // A preamble in progress: its words can look like a repeat.
        if let next = s.preamble?.first, ArabicMatch.sameLetters(w.filter { !$0.isDagger }, next) {
            s.preamble = s.preamble?.dropFirst()
            return
        }

        // 1. A repeat run in progress.
        if let p = s.repeatPtr, p < s.cursor {
            if sameLetters(w, p) {
                s.repeatPtr = p + 1
                return
            }
            if isFragment(w, p) { return }
        }

        // 2. The expected word.
        guard s.cursor < ref.count else { return }
        // 1b. The first letter of this word was heard on the end of the word before it (الذين جا for الذي نجا): the rest is enough.
        if let letter = s.glued {
            s.glued = nil
            let rests = refs(s.cursor).filter { ArabicMatch.sameLetters([letter], [$0[0]], whitelist: config.whitelist) }.map { Array($0.dropFirst()) }
            if !rests.isEmpty, ArabicMatch.compare(w, refs: rests, mode: .stop, whitelist: config.whitelist) == .correct {
                reveal(&s, ordinal: item.ordinal)
                return
            }
        }
        let hadStopEvidence = stop
        switch judge(w, s.cursor, stop: stop, isLast: isLast) {
        case .correct:
            if hadStopEvidence { stopLabel[s.cursor] = true }
            s.preamble = nil
            reveal(&s, ordinal: item.ordinal)
            return
        case .pending:
            s.pending = s.cursor
            return
        case .mistake:
            break
        }

        // 3. Sticky positive: a revision of a revealed word is never a mistake. It may now be the next word instead.
        if let flat = s.sticky[item.ordinal] {
            // Revealed live on a stop (a dip in the voice, e.g. ع before its vowel): a final vowel the finished word clearly has still counts.
            if flat == s.cursor, stopLabel[flat] == true, sameLetters(w, flat), refs(flat).allSatisfy({ ArabicMatch.finalVowelDiffers(w, $0) }) {
                s.mistakeWords.insert(flat)
                s.attempts.append(Attempt(flat: flat, heard: item.word.text, start: item.word.start, end: item.word.end))
            }
            // The revision may now cover this word and the next (merged): reveal both, never red the sticky word.
            if flat == s.cursor, s.cursor + 1 < ref.count {
                var m = s
                if merge(&m, w, item, stop: stop, isLast: isLast), m.mistakeWords == s.mistakeWords, m.cursor > s.cursor {
                    s = m
                    return
                }
            }
            // Revealed live by step 6 from a wrong start (لَهُوَ for هُوَ): the start is still wrong when the word is committed.
            if flat == s.cursor, !s.mistakeWords.contains(flat), hasWrongStart(w, flat, stop: stop || stopLabel[flat] == true, isLast: isLast) {
                s.mistakeWords.insert(flat)
                s.attempts.append(Attempt(flat: flat, heard: item.word.text, start: item.word.start, end: item.word.end))
            }
            if flat >= s.cursor {
                for skipped in s.cursor...flat {
                    if stuck.contains(skipped) || skipped == flat { s.revealed.insert(skipped) }
                    // Standard: a word the live layer passed over in red is red when this catches up.
                    else if config.strictness == .standard { s.mistakeWords.insert(skipped) }
                }
                s.cursor = flat + 1
                s.repeatPtr = nil
                // A revision of the word already revealed live by 3a (الذين for الذي): the glued letter is still owed to the next token.
                if let last = w.last, w.count > 2, s.cursor < ref.count,
                   refs(s.cursor).contains(where: { ArabicMatch.sameLetters([last], [$0[0]], whitelist: config.whitelist) }),
                   judge(Array(w.dropLast()), flat, stop: true, isLast: false) == .correct {
                    s.glued = last
                }
            }
            guard s.cursor < ref.count else { return }
            let label = isStop(words, i) || stopLabel[s.cursor] == true
            switch judge(w, s.cursor, stop: label, isLast: isLast) {
            case .correct:
                if label { stopLabel[s.cursor] = true }
                reveal(&s, ordinal: item.ordinal)
            case .pending:
                s.pending = s.cursor
            case .mistake:
                break
            }
            return
        }

        // 3a. A word with the next word's first letter glued on its end: take the letter off, the next token must then start with it.
        if w.count > 2, s.cursor + 1 < ref.count,
           refs(s.cursor + 1).contains(where: { ArabicMatch.sameLetters([w[w.count - 1]], [$0[0]], whitelist: config.whitelist) }),
           judge(Array(w.dropLast()), s.cursor, stop: true, isLast: false) == .correct {
            reveal(&s, ordinal: item.ordinal)
            s.glued = w.last
            return
        }

        // 3b. Two reference words said as one with the nun assimilated (أَنْ لَا heard as أَلَّا).
        if mergedAsOne(&s, w, item, stop: stop, isLast: isLast) { return }

        // 4. Merge: two reference words heard as one.
        if s.cursor + 1 < ref.count, merge(&s, w, item, stop: stop, isLast: isLast) { return }

        // 5. Split: one reference word heard as two.
        if i + 1 < words.count {
            let joined = ArabicMatch.parse(item.word.text + words[i + 1].word.text)
            let lastPart = i + 1 == words.count - 1 && !stopDecidable(words, i + 1)
            if judge(joined, s.cursor, stop: isStop(words, i + 1), isLast: lastPart) == .correct {
                s.sticky[words[i + 1].ordinal] = s.cursor  // the second half lands on the revealed word
                reveal(&s, ordinal: item.ordinal)
                return
            }
        }

        // 6. Glued restart: a fragment and the whole word with no space. Once the cursor word is red, any stray leftover
        // of the failed attempt may also come glued on: the tail must still be exactly the cursor word (#118). The
        // leftover must not itself be one of the next words, which would be a skip.
        if w.count > 1 {
            let retry = s.mistakeWords.contains(s.cursor)
            let ahead = (1...3).map { s.cursor + $0 }.filter { $0 < ref.count }
            for k in 1..<w.count {
                let head = Array(w[..<k])
                let clean = isRestart(head, of: s.cursor)
                // A wrong start corrected at once (no red yet): the word is red, then counted as said, so the cursor goes on.
                guard clean || !ahead.contains(where: { sameLetters(head, $0) }) else { continue }
                let rest = Array(w[k...])
                guard sameLetters(rest, s.cursor) else { continue }
                switch judge(rest, s.cursor, stop: stop, isLast: isLast) {
                case .correct:
                    if hadStopEvidence { stopLabel[s.cursor] = true }
                    if !retry && !clean {
                        s.mistakeWords.insert(s.cursor)
                        s.attempts.append(Attempt(flat: s.cursor, heard: item.word.text, start: item.word.start, end: item.word.end))
                    }
                    reveal(&s, ordinal: item.ordinal)
                    return
                case .pending:
                    s.pending = s.cursor
                    return
                case .mistake:
                    break
                }
            }
        }

        // 7. Restarting the expected word.
        if isFragment(w, s.cursor) { return }

        // 7b. Standard: the retry of the word just passed over, before it reads as a repeat start.
        if config.strictness == .standard, standardRetry(&s, w, item, stop: stop, isLast: isLast) { return }

        // 8, 9. Starting a repeat inside the session.
        if s.cursor > bound {
            var best: (run: Int, flat: Int)?
            for j in bound..<s.cursor where sameLetters(w, j) {
                var run = 0
                while j + 1 + run < s.cursor, i + 1 + run < words.count,
                      sameLetters(ArabicMatch.parse(words[i + 1 + run].word.text), j + 1 + run) { run += 1 }
                if best == nil || run >= best!.run { best = (run, j) }
            }
            if let best {
                s.repeatPtr = best.flat + 1
                return
            }
            if (bound..<s.cursor).contains(where: { isFragment(w, $0) }) { return }
        }

        // 10. Isti'adha or basmala, possibly still arriving.
        if preamble(&s, w, words, i, isLast: isLast) { return }

        // 10b. Standard: the retry of the word passed over, or a skipped word.
        if config.strictness == .standard, standardSkip(&s, words, i, w, stop: stop, isLast: isLast) { return }

        // 11. Anything else is a mistake on the expected word, unless the last word may still be revised.
        flag(&s, item, isLast: isLast)
    }

    /// With `holdLastRed`, a provisional last word waits as pending; red only once it is decidable (a later word, a stop, or silence).
    private func flag(_ s: inout State, _ item: Item, isLast: Bool) {
        if isLast, config.holdLastRed { s.pending = s.cursor } else { red(&s, item) }
    }

    private func mergedAsOne(_ s: inout State, _ w: [LetterCluster], _ item: Item, stop: Bool, isLast: Bool) -> Bool {
        let forms = reference.merged[s.cursor]
        guard !forms.isEmpty else { return false }
        switch ArabicMatch.compare(w, refs: forms, mode: stop ? .stop : (isLast ? .provisionalEnd : .connected), whitelist: config.whitelist) {
        case .correct:
            reveal(&s, ordinal: item.ordinal)
            reveal(&s, ordinal: item.ordinal)
            return true
        case .pending:
            s.pending = s.cursor
            return true
        case .mistake:
            return false
        }
    }

    /// `w` is the next two reference words with no space. True when it was judged.
    private func merge(_ s: inout State, _ w: [LetterCluster], _ item: Item, stop: Bool, isLast: Bool) -> Bool {
        let c = s.cursor
        // One wrong letter in the second part still reads as these two words, more is some other word.
        let parts = refs(c).lazy.compactMap { first -> ([LetterCluster], [LetterCluster])? in
            guard w.count > first.count else { return nil }
            let head = Array(w[..<first.count]), rest = Array(w[first.count...])
            let reads = refs(c + 1).contains { second in
                second.count == rest.count
                    && zip(rest, second).filter { !ArabicMatch.sameLetters([$0], [$1], whitelist: config.whitelist) }.count <= 1
            }
            return reads && sameLetters(head, c) ? (head, rest) : nil
        }.first
        guard let (head, rest) = parts else { return false }
        guard judge(head, c, stop: false, isLast: false) == .correct else {
            flag(&s, item, isLast: isLast)
            return true
        }
        reveal(&s, ordinal: item.ordinal)
        let label = stop || stopLabel[s.cursor] == true
        switch judge(rest, s.cursor, stop: label, isLast: isLast) {
        case .correct: reveal(&s, ordinal: item.ordinal)
        case .pending: s.pending = s.cursor
        case .mistake: flag(&s, item, isLast: isLast)
        }
        return true
    }

    /// True when `w` belongs to an isti'adha or basmala: complete, or as far as the words so far reach.
    private func preamble(_ s: inout State, _ heard: [LetterCluster], _ words: [Item], _ i: Int, isLast: Bool) -> Bool {
        let w = heard.filter { !$0.isDagger }
        if isLast, let next = s.preamble?.first, ArabicMatch.isFragment(w, of: next) { return true }
        s.preamble = nil
        let c = s.cursor
        let surahStart = c == 0 || reference.words[c].surah != reference.words[c - 1].surah
        // A basmala only opens a surah: anywhere else it is a wrong word.
        for sequence in surahStart ? [Self.istiadha, Self.basmala] : [Self.istiadha] {
            if isLast, ArabicMatch.isFragment(w, of: sequence[0]) { return true }
            guard ArabicMatch.sameLetters(w, sequence[0]) else { continue }
            let following = words[(i + 1)...].map { ArabicMatch.parse($0.word.text).filter { !$0.isDagger } }
            let fits = zip(following, sequence.dropFirst()).enumerated().allSatisfy { index, pair in
                ArabicMatch.sameLetters(pair.0, pair.1)
                    || (index == following.count - 1 && ArabicMatch.isFragment(pair.0, of: pair.1))
            }
            if fits {
                s.preamble = sequence.dropFirst()
                return true
            }
        }
        return false
    }

    // MARK: Locator

    /// Looks for the one place the recent words fit. Identical passages keep it waiting: it never guesses.
    private mutating func scan() {
        let words = lockBuffer + kept(tail)
        // A last tail word that is only a prefix doesn't count yet.
        var ends = [words.count]
        if let last = words.last, !last.isFinal { ends.append(words.count - 1) }
        for end in ends {
            guard let lead = afterPreamble(words[..<end]), end - lead >= config.lockMinWords else { continue }
            let run = words[lead..<end].map { ArabicMatch.parse($0.word.text) }
            guard let hit = uniqueHit(run) else { continue }
            // A tentative last word may still be growing: «رَبِّهِ» on its way to «رَبِّهِمْ» must not pull the lock away
            // from a longer match that doesn't include it.
            if end == words.count, words[end - 1].isFinal == false, let before = suffixMatches(Array(run.dropLast())).last,
               before.count >= hit.count, !before.hits.contains(where: { $0 + before.count == hit.flat + hit.count - 1 }) { continue }
            // A word still being decoded that is only the start of the next word elsewhere (إنّ for إنا) can't pick the place.
            if end == words.count, lockBuffer.last?.ordinal != words[end - 1].ordinal, let last = run.last,
               let before = suffixMatches(Array(run.dropLast())).last, before.count == run.count - 1,
               before.hits.contains(where: { $0 + before.count < reference.words.count && $0 + before.count != hit.flat + hit.count - 1 && isFragment(last, $0 + before.count) }) { continue }
            lock(words: words, lead: lead, firstMatched: end - hit.count, flat: hit.flat)
            return
        }
    }

    /// The only place the last k >= lockMinWords words occur, smallest such k.
    private func uniqueHit(_ run: [[LetterCluster]]) -> (flat: Int, count: Int)? {
        suffixMatches(run).first { $0.count >= config.lockMinWords && $0.hits.count == 1 }.map { ($0.hits[0], $0.count) }
    }

    /// Where the last k words of the run occur, for k = 1, 2, ... while there is any such place.
    private func suffixMatches(_ run: [[LetterCluster]]) -> [(count: Int, hits: [Int])] {
        var out: [(count: Int, hits: [Int])] = []
        var candidates: [Int]?
        for k in stride(from: 1, through: run.count, by: 1) {
            let word = run[run.count - k]
            guard let key = reference.keyIDs[ArabicMatch.letterKey(word)] else { break }
            if let current = candidates {
                candidates = current.compactMap { p in
                    p > 0 && reference.keys[p - 1] == key && sameLetters(word, p - 1) ? p - 1 : nil
                }
            } else {
                candidates = reference.keys.indices.filter { reference.keys[$0] == key && sameLetters(word, $0) }
            }
            guard let hits = candidates, !hits.isEmpty else { break }
            out.append((k, hits))
        }
        return out
    }

    /// Index just after the last preamble among the words; nil while they end inside one. Found anywhere, not only at
    /// the start: noise or a restart before it must not let «بِاللَّهِ مِنَ الشَّيْطَانِ» lock at 16:98.
    private func afterPreamble(_ words: ArraySlice<Item>) -> Int? {
        let w = words.map { ArabicMatch.parse($0.word.text).filter { !$0.isDagger } }
        let fits = { (i: Int, sequence: [[LetterCluster]], m: Int) in
            (0..<3).allSatisfy { ArabicMatch.sameLetters(w[i + $0], sequence[m + $0]) }
        }
        var lead = 0
        for i in stride(from: 0, to: w.count - 2, by: 1) {
            for sequence in [Self.istiadha, Self.basmala] {
                for m in 0...(sequence.count - 3) where fits(i, sequence, m) {
                    if m + 3 == sequence.count { lead = i + 3 } else if i + 3 == w.count { return nil }
                }
            }
        }
        return lead
    }

    private mutating func lock(words: [Item], lead: Int, firstMatched: Int, flat: Int) {
        // Walk back through the buffer to the first recited word, skipping fragments.
        var first = flat
        var firstIndex = firstMatched
        var index = firstIndex - 1
        while index >= lead {
            let w = ArabicMatch.parse(words[index].word.text)
            if first > 0, sameLetters(w, first - 1) {
                first -= 1
                firstIndex = index
            } else if !isFragment(w, first), !(first > 0 && isFragment(w, first - 1)) {
                break
            }
            index -= 1
        }

        firstRecited = first
        bound = first
        let ayah = reference.words[first].ayahIndex
        while bound > 0, reference.words[bound - 1].ayahIndex == ayah { bound -= 1 }
        phase = .tracking
        committed = State()
        committed.cursor = first

        // Replay the matched buffer; anything before the first recited word was not part of it.
        let buffered = lockBuffer.count
        lockOrdinal = words[firstIndex].ordinal
        lockBuffer = []
        let all = words[firstIndex...].map { $0 }
        for i in all.indices where firstIndex + i < buffered {
            var s = committed
            step(&s, all, i, isLast: false)
            stamp(s, over: committed, at: all[i].word.start)
            logHeard(all[i].word, s, over: committed)
            committed = s
            stuck.formUnion(s.revealed)
        }
    }
}
