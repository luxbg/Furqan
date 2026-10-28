import Foundation

/// Verdict on one Quran word in this session. A wrong verdict is sticky: reciting the word right later (a repeat or
/// a self-correction) does not clear it.
enum WordMark: Equatable {
    case correct
    case wrong(MistakeNote)

    var isWrong: Bool { if case .wrong = self { true } else { false } }
}

/// Whole-Quran skeleton bigram index: where else a run of heard words is Quran text (a jump the tracker ignores).
nonisolated final class QuranTextIndex {
    private let flat: [FlatWord]
    private let bigrams: [String: [Int]]

    init(flat: [FlatWord]) {
        self.flat = flat
        var bigrams: [String: [Int]] = [:]
        for p in flat.indices.dropLast() { bigrams[flat[p].skeleton + " " + flat[p + 1].skeleton, default: []].append(p) }
        self.bigrams = bigrams
    }

    /// Longest run of `words` from `i` that is Quran text somewhere (2+ words), and the flat index after it.
    func run(_ words: [ObservedWord], at i: Int) -> (length: Int, next: Int)? {
        guard i + 1 < words.count, let starts = bigrams[words[i].skeleton + " " + words[i + 1].skeleton] else { return nil }
        var best: (length: Int, next: Int)?
        for p in starts {
            var n = 2
            while i + n < words.count, p + n < flat.count, words[i + n].skeleton == flat[p + n].skeleton { n += 1 }
            if n > (best?.length ?? 0) { best = (n, p + n) }
        }
        return best
    }
}

/// Word-level recitation state, fed one heard word at a time. Pure: no I/O, no ASR.
///
/// Flat-word indices into `QuranDatabase.flatWords`:
/// - `start` S: where the session locked. Text before it is never tracked.
/// - `frontier` F: the next never-reached word. Only grows.
/// - `cursor` c ∈ [S, F]: where the reciter is now. Moves back on a repeat, forward freely up to F, past F only
///   by reciting (or skipping at most to the end of the next ayah).
/// [S, F) is every word reached; each has a `marks` verdict.
struct TrackState {
    private(set) var isLocked = false
    private(set) var start = 0
    private(set) var frontier = 0
    private(set) var cursor = 0
    /// Flat index of the most recently recited word (drives the highlight).
    private(set) var lastMatched: Int?
    /// Strict mode: why the reciter is stuck at the frontier, if they are.
    private(set) var halt: HaltReason?
    private(set) var marks: [Int: WordMark] = [:]
    /// Ongoing run of heard Quran text outside the allowed range: the flat index it continues at.
    private var awayNext: Int?
    var strictness = RecitationStrictness()

    /// Words reached so far, each judged once (a repeat doesn't add).
    var attempted: Int { marks.count }
    var wrongIndices: Set<Int> { Set(marks.compactMap { $0.value.isWrong ? $0.key : nil }) }

    mutating func lock(at flatIndex: Int) {
        isLocked = true
        start = flatIndex
        frontier = flatIndex
        cursor = flatIndex
    }

    enum Move: Equatable {
        /// The expected word(s) at the cursor; `mistake` = heard with the wrong harakat.
        case match(WordJudge.Match, mistake: MistakeNote?)
        /// A muqatta'at opener the ASR leaves out (it drops them), recited before the next word.
        case openerPass
        /// Isti'adha / basmala / "sadaqa Allah": not Quran text at this point, not a mistake.
        case exempt(Int)
        /// Cut-off start of the expected word, then the full word.
        case fragment(mistake: MistakeNote?)
        /// Repeat from (or move forward to) `p` inside the reached text.
        case relocate(Int)
        /// Jump past the frontier to `p` (at most to the end of the next ayah).
        case skip(Int)
        /// A different word (near-miss, or a substitute followed by the right continuation) in place of the cursor's.
        case wrongWord(String)
        /// Quran text outside the allowed range: ignored.
        case away(Int, next: Int)
        /// An extra word that is no Quran text here.
        case insertion(String)

        var isMistake: Bool {
            switch self {
            case .match(_, let m), .fragment(let m): m != nil
            case .skip, .wrongWord, .insertion: true
            case .openerPass, .exempt, .relocate, .away: false
            }
        }
    }

    enum Decision: Equatable {
        case move(Move)
        /// The word can't be told apart yet: wait for the next one.
        case needMore
    }

    /// Classifies `words[i]` at the current cursor. `end`: no more words will follow (the reciter is silent), so
    /// lookahead that isn't there won't come.
    func decide(_ words: [ObservedWord], at i: Int, end: Bool, flat: [FlatWord], index: QuranTextIndex) -> Decision {
        let c = cursor
        guard c < flat.count else { return .move(.away(1, next: flat.count)) }
        let word = words[i]
        let lookahead = i + 1 < words.count

        if let m = WordJudge.match(words, at: i, expected: c, flat: flat) {
            // A merge with the next word ("ان" + "ما") may still be coming.
            if m.observed == 1, m.expected == 1, !lookahead, !end, word.skeleton != flat[c].skeleton { return .needMore }
            let atPause = words[i + m.observed - 1].pauseAfter || (end && i + m.observed == words.count)
            let ok = WordJudge.tashkeelAcceptable(words, at: i, match: m, expected: c, flat: flat, atPause: atPause, strictness: strictness)
            let heard = words[i..<(i + m.observed)].map(\.tashkeel).joined()
            return .move(.match(m, mistake: ok ? nil : MistakeNote(reason: .tashkeel, heard: heard)))
        }

        if let awayNext, awayNext < flat.count, word.skeleton == flat[awayNext].skeleton {
            return .move(.away(1, next: awayNext + 1))
        }

        for phrase in WordJudge.Phrase.allCases {
            switch WordJudge.phrase(phrase, in: words, at: i, end: end) {
            case .length(let n): return .move(.exempt(n))
            case .needMore: return .needMore
            case nil: continue
            }
        }

        if MuqattaatFolding.isOpener(flat[c]), WordJudge.match(words, at: i, expected: c + 1, flat: flat) != nil {
            return .move(.openerPass)
        }

        // Everything below is told apart by what comes next.
        if !lookahead, !end { return .needMore }

        if WordJudge.isFragment(word, of: flat[c]), WordJudge.match(words, at: i + 1, expected: c, flat: flat) != nil {
            let ok = WordJudge.fragmentTashkeelAcceptable(word, of: flat[c], strictness: strictness)
            return .move(.fragment(mistake: ok ? nil : MistakeNote(reason: .tashkeel, heard: word.tashkeel)))
        }

        if let target = jumpTarget(words, at: i, end: end, flat: flat) { return .move(target) }

        let substitute = WordJudge.match(words, at: i + 1, expected: c + 1, flat: flat) != nil
        if WordJudge.isNearMiss(word, of: flat[c], strictness: strictness) || substitute {
            return .move(.wrongWord(word.tashkeel))
        }

        // Two common words ("مِنَ الْأَمْرِ") are Quran text in many places: a jump needs three.
        if let run = index.run(words, at: i) {
            // The jump ends where the reciter comes back to the expected word.
            let back = (1..<run.length).first { WordJudge.match(words, at: i + $0, expected: c, flat: flat) != nil }
            let length = back ?? run.length
            if length >= Self.awayMinRun { return .move(.away(length, next: run.next - (run.length - length))) }
            if back == nil, i + length == words.count, !end { return .needMore }
        }
        return .move(.insertion(word.tashkeel))
    }

    /// Words of Quran text elsewhere that make a jump (ignored) rather than an inserted word.
    static let awayMinRun = 3

    /// Repeat / forward move inside [S, F], or a skip past F to the end of the next ayah: the heard words must match
    /// 2+ words there (1 for a stutter on the word just recited, or a short skip when nothing more will come).
    private func jumpTarget(_ words: [ObservedWord], at i: Int, end: Bool, flat: [FlatWord]) -> Move? {
        let c = cursor
        var best: (run: Int, p: Int)?
        func consider(_ p: Int, minRun: Int) {
            guard p != c, p < flat.count else { return }
            let run = Self.runLength(words, at: i, from: p, flat: flat)
            guard run >= minRun else { return }
            // Longest run; on a tie the nearest to the cursor.
            if run > (best?.run ?? 0) || (run == best?.run && abs(p - c) < abs(best!.p - c)) { best = (run, p) }
        }
        for p in start...min(frontier, flat.count - 1) { consider(p, minRun: p == c - 1 ? 1 : 2) }
        let skipEnd = Self.endOfNextAyah(after: frontier, flat: flat)
        if frontier + 1 <= skipEnd {
            for p in (frontier + 1)...skipEnd { consider(p, minRun: end && p <= frontier + 3 ? 1 : 2) }
        }
        guard let best else { return nil }
        return best.p <= frontier ? .relocate(best.p) : .skip(best.p)
    }

    private static func runLength(_ words: [ObservedWord], at i: Int, from p: Int, flat: [FlatWord]) -> Int {
        var (wi, fp, run) = (i, p, 0)
        while wi < words.count, fp < flat.count, let m = WordJudge.match(words, at: wi, expected: fp, flat: flat) {
            wi += m.observed
            fp += m.expected
            run += m.observed
        }
        return run
    }

    /// Last flat index of the ayah after the one holding `f`.
    private static func endOfNextAyah(after f: Int, flat: [FlatWord]) -> Int {
        guard f < flat.count else { return flat.count - 1 }
        var p = f
        var ayahsLeft = 2
        var ayah = flat[f].ayahIndex
        while p + 1 < flat.count {
            if flat[p + 1].ayahIndex != ayah {
                ayahsLeft -= 1
                if ayahsLeft == 0 { break }
                ayah = flat[p + 1].ayahIndex
            }
            p += 1
        }
        return p
    }

    /// Applies `move`; returns how many heard words it consumed (0 = the cursor moved, the same word is judged
    /// again at the new cursor).
    mutating func apply(_ move: Move, flat: [FlatWord]) -> Int {
        if case .away = move {} else { awayNext = nil }
        let strictAtFrontier = strictness.haltOnMistake && cursor == frontier
        switch move {
        case .match(let m, let mistake):
            if let mistake {
                markWrong(cursor, mistake)
                if strictAtFrontier {
                    halt = halt ?? mistake.reason
                    return m.observed
                }
            }
            for k in cursor..<min(cursor + m.expected, flat.count) where marks[k] == nil { marks[k] = .correct }
            advance(by: m.expected)
            return m.observed
        case .openerPass:
            if marks[cursor] == nil { marks[cursor] = .correct }
            advance(by: 1)
            return 0
        case .exempt(let n):
            return n
        case .fragment(let mistake):
            if let mistake {
                markWrong(cursor, mistake)
                if strictAtFrontier { halt = halt ?? mistake.reason }
            }
            return 1
        case .relocate(let p):
            cursor = p
            return 0
        case .skip(let p):
            if strictness.haltOnMistake {
                markWrong(frontier, MistakeNote(reason: .skippedWord, heard: ""))
                cursor = frontier
                halt = halt ?? .skippedWord
                return 1
            }
            for k in frontier..<p { markWrong(k, MistakeNote(reason: .skippedWord, heard: "")) }
            cursor = p
            frontier = p
            halt = nil
            return 0
        case .wrongWord(let heard):
            markWrong(cursor, MistakeNote(reason: .wrongWord, heard: heard))
            if strictAtFrontier {
                halt = halt ?? .wrongWord
                return 1
            }
            advance(by: 1)
            return 1
        case .away(let n, let next):
            awayNext = next
            return n
        case .insertion(let heard):
            markWrong(cursor, MistakeNote(reason: .addedWord, heard: heard))
            return 1
        }
    }

    /// Strict mode: the reciter overruled the word they are halted on (the ASR misheard it): take it as recited.
    mutating func acceptHalted() {
        guard halt != nil else { return }
        halt = nil
        cursor = frontier
        advance(by: 1)
    }

    private mutating func markWrong(_ k: Int, _ note: MistakeNote) {
        if marks[k]?.isWrong != true { marks[k] = .wrong(note) }
    }

    private mutating func advance(by n: Int) {
        lastMatched = cursor + n - 1
        cursor += n
        if cursor > frontier {
            frontier = cursor
            halt = nil
        }
    }
}
