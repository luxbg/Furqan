import Foundation

/// One word of the live hypothesis: skeleton (L0, for locating) and
/// tashkeel-normalized (L1, for strict compare) forms.
struct ObservedWord: Equatable {
    let skeleton: String
    let tashkeel: String
    /// The reciter stopped after this word (a gap in the audio), so its last letter was said with sukun.
    var pauseAfter = false
}

enum HaltReason: Equatable {
    /// A near-miss of the expected word was recited instead of it.
    case wrongWord
    /// A word further ahead was recited before the expected one.
    case skippedWord
    /// Right word, wrong (or missing) harakah/shadda/sukun.
    case tashkeel
}

struct RecitationStrictness {
    /// Halt on any L1 text diff vs ground truth (either Tanzil variant).
    /// The one knob to relax when false-halt rate on correct recitation is
    /// too high - e.g. swap for a token-logprob gate later.
    var haltOnTashkeel = true
    /// Strict mode: a wrong/skipped/tashkeel-diff word halts at the frontier until it is recited correctly. Off:
    /// the word is counted as a mistake (shown red) and the frontier moves on without it.
    var haltOnMistake = true
    /// Commit a word that already matches the expected text off a single
    /// decode instead of waiting for a second agreeing one (saves a whole
    /// decode of latency). Mistakes still need agreement.
    var commitMatchesImmediately = true
    /// Show the final (still unconfirmed) word as soon as one decode
    /// matches it, instead of waiting for the next word to start or a
    /// second decode. Display-only: the strict machine never trusts it, so
    /// a later decode that disagrees (tashkeel flip, wrong word) halts as
    /// usual and the word is hidden again. Costs a brief visible flash on
    /// a real mistake; saves up to ~0.3 s on every correct word.
    var tentativeLastWord = true
    /// Max skeleton edit distance for a heard word to count as an attempt
    /// at the expected word (halts) rather than unrelated speech (ignored).
    var wrongWordEditDistance = 2
    /// Consecutive already-recited words that must match for the cursor
    /// to relocate (backtrack).
    var relocationMinRun = 2
    /// Provisional locks reject if this many words arrive with not a
    /// single word verified since the lock.
    var provisionalDeadWordLimit = 12
}

/// Pure strict word-level recitation state - no I/O, no ASR.
///
/// Vocabulary (flat-word indices into `QuranDatabase.flatWords`):
/// - `start` S: first word recited after locking (immutable per lock).
/// - `frontier` F: next never-recited word. Only ever grows, by exactly one
///   per verified word recited at `cursor == frontier`.
/// - `cursor` c ∈ [S, F]: where the reciter currently is. Moves back on a
///   repeat of already-recited text, never past F.
/// Recited set R = [S, F) is therefore always contiguous.
struct RecitationStateMachine {
    enum Phase: Equatable {
        case unlocked
        /// Locked off thin evidence; `remaining` more words must verify.
        case provisional(remaining: Int)
        case locked
    }

    struct Outcome: Equatable {
        /// Words whose commit advanced the cursor this call.
        var matchedWords = 0
        /// Index (into the `words` passed in) of the last word consumed -
        /// callers anchor their next observed tail on it.
        var lastConsumedIndex: Int?
        /// A provisional lock failed verification: caller should unlock
        /// and exclude the ayah.
        var rejectProvisional = false
        /// Every mistake seen at the frontier this call - including ones
        /// the reciter corrected within the same stable tail, which never
        /// leave a standing halt.
        var errors: [FrontierError] = []
        /// Non-strict only: flat indices the frontier moved past as mistakes.
        var mistakesPassed: [Int] = []
    }

    struct FrontierError: Equatable {
        let flatIndex: Int
        let reason: HaltReason
        /// What was actually heard (tashkeel-normalized) at that point.
        let heard: String
    }

    private(set) var phase: Phase = .unlocked
    private(set) var start = 0
    private(set) var frontier = 0
    private(set) var cursor = 0
    /// Flat index of the most recently matched word (drives highlight).
    private(set) var lastMatched: Int?
    private(set) var halt: HaltReason?
    var strictness = RecitationStrictness()

    private static let basmala = ["بسم", "الله", "الرحمن", "الرحيم"]

    var isLocked: Bool { phase != .unlocked }

    mutating func lock(at flatIndex: Int, provisionalWords: Int = 0) {
        start = flatIndex
        frontier = flatIndex
        cursor = flatIndex
        lastMatched = nil
        halt = nil
        phase = provisionalWords > 0 ? .provisional(remaining: provisionalWords) : .locked
    }

    mutating func unlock() {
        phase = .unlocked
        halt = nil
        lastMatched = nil
    }

    /// Feeds `words` (the stable observed tail since the anchor, in
    /// order). Idempotent over repeated ticks: the same words re-fed after
    /// a commit only re-find the already-committed prefix as unrelated /
    /// backtrack-free no-ops because callers re-anchor past consumed words.
    /// `pauseAfterLast`: trailing silence follows the final word, so a
    /// waqf (pause) form of it is acceptable.
    ///
    /// `settledCount`: only words before this index may be judged a
    /// *mistake* (wrong/skipped/tashkeel) - later words are still
    /// unstable (not yet confirmed by a second decode, or the final word
    /// still being spoken and truncated mid-word). They can still
    /// *commit* if they already match, which is what keeps latency to a
    /// single decode for correct recitation. Defaults to all words.
    mutating func process(
        words: [ObservedWord], pauseAfterLast: Bool, settledCount: Int? = nil, flat: [FlatWord]
    ) -> Outcome {
        let settled = settledCount ?? words.count
        var outcome = Outcome()
        guard isLocked, !flat.isEmpty else { return outcome }

        var i = 0
        var pending: HaltReason?
        var standing = halt
        let frontierAtEntry = frontier

        while i < words.count, cursor < flat.count {
            if let skip = basmalaLength(words, at: i, flat: flat) {
                i += skip
                outcome.lastConsumedIndex = i - 1
                continue
            }

            if let m = matchL0(words, at: i, cursor: cursor, flat: flat) {
                let atPause = (pauseAfterLast && i + m.observed == words.count) || words[i + m.observed - 1].pauseAfter
                if cursor == frontier, strictness.haltOnTashkeel, !m.loose,
                   !tashkeelAcceptable(words, at: i, observed: m.observed, expected: m.expected, flat: flat, atPause: atPause) {
                    if i + m.observed > settled { break }
                    let error = FrontierError(flatIndex: cursor, reason: .tashkeel, heard: words[i..<(i + m.observed)].map(\.tashkeel).joined())
                    outcome.errors.append(error)
                    if strictness.haltOnMistake {
                        pending = .tashkeel
                        i += m.observed
                        continue
                    }
                    outcome.mistakesPassed.append(error.flatIndex)
                }
                lastMatched = cursor + m.expected - 1
                cursor += m.expected
                if cursor > frontier {
                    outcome.matchedWords += cursor - frontier
                    standing = nil
                    frontier = cursor
                }
                i += m.observed
                outcome.lastConsumedIndex = i - 1
                pending = nil
                continue
            }

            if let target = relocationTarget(words, at: i, flat: flat), target != cursor {
                cursor = target
                pending = nil
                continue
            }

            if i >= settled { break }
            if cursor == frontier, pending == nil, standing == nil, let (reason, ahead) = classifyMismatch(words[i], cursor: cursor, flat: flat) {
                outcome.errors.append(FrontierError(flatIndex: cursor, reason: reason, heard: words[i].tashkeel))
                if strictness.haltOnMistake {
                    pending = reason
                } else {
                    // Non-strict: the wrong word(s) are passed over; a skip lands on the word actually heard.
                    let passed = reason == .skippedWord ? ahead : 1
                    for k in 0..<passed { outcome.mistakesPassed.append(cursor + k) }
                    cursor += passed
                    frontier = cursor
                    outcome.matchedWords += passed
                    if reason == .skippedWord { continue }
                    lastMatched = cursor - 1
                    outcome.lastConsumedIndex = i
                }
            }
            i += 1
        }

        // Sticky: a halt only clears when the frontier word is finally
        // recited correctly (the rolling window can drop the wrong word
        // from view long before that happens).
        halt = frontier > frontierAtEntry ? pending : (pending ?? standing)

        // A halt while provisional doesn't reject: a reciter's own mistake
        // looks the same as a wrong lock, and a wrong lock reveals itself
        // by *nothing* verifying (dead-word limit) - rejecting on the
        // first mistake would also exclude the correct ayah.
        if case .provisional(let remaining) = phase {
            let left = remaining - (frontier - frontierAtEntry)
            if left <= 0, halt == nil {
                phase = .locked
            } else {
                phase = .provisional(remaining: max(1, left))
                if frontier == start, words.count > strictness.provisionalDeadWordLimit {
                    outcome.rejectProvisional = true
                }
            }
        }
        return outcome
    }

    // MARK: - Matching

    /// L0 match of observed words at `i` against the expected word at `c`:
    /// plain, two observed tokens merged (ASR split one word), or one
    /// observed token covering two expected words (rasm fuses what Tanzil
    /// spells separately).
    private func matchL0(_ words: [ObservedWord], at i: Int, cursor c: Int, flat: [FlatWord]) -> (observed: Int, expected: Int, loose: Bool)? {
        let expected = flat[c].skeleton
        if words[i].skeleton == expected { return (1, 1, false) }
        if i + 1 < words.count, words[i].skeleton + words[i + 1].skeleton == expected { return (2, 1, false) }
        if c + 1 < flat.count, flat[c + 1].ayahIndex == flat[c].ayahIndex,
           words[i].skeleton == expected + flat[c + 1].skeleton {
            return (1, 2, false)
        }
        // Same letters, word boundary in the wrong place: the ASR moved a letter onto the neighbouring word
        // ("الحم دلله"). Harakat are still judged, on the joined pair.
        if i + 1 < words.count, c + 1 < flat.count, flat[c + 1].ayahIndex == flat[c].ayahIndex,
           words[i].skeleton + words[i + 1].skeleton == expected + flat[c + 1].skeleton {
            return (2, 2, false)
        }
        // A silent final alif (نَسُوا, أَنَا in wasl) the ASR left out because it isn't pronounced.
        if flat[c].silentFinalAlif, words[i].skeleton == String(expected.dropLast()) { return (1, 1, false) }
        // A bare trailing alif is the tanween-fatha seat (أَجَلًا vs أَجَلٌ): the harakah is the evidence there, so
        // it is judged, not waved through as spelling.
        // The ASR writes ص for a س it heard (قِرْطَاصٍ for قِرْطَاسٍ): same word, spelling only; harakat still judged.
        if Self.foldSad(words[i].skeleton) == Self.foldSad(expected) { return (1, 1, false) }
        if Self.differsOnlyByLongVowelLetter(words[i].skeleton, expected) {
            return (1, 1, !Self.differsOnlyByFinalAlif(words[i].skeleton, expected))
        }
        // The model's known letter mix-ups (ن for ل, ز for ذ ...): its error, not the reciter's. Spelling only, so
        // harakat are not judged.
        if Self.differsByConfusableLetter(words[i].skeleton, expected) { return (1, 1, true) }
        // Idgham: a nun assimilated into the next word's ل/ر/م/و/ي is written once (فَإِلَّمْ) but the ASR splits
        // it back out ("فَإِنْ لَمْ").
        if i + 1 < words.count, words[i].skeleton.hasSuffix("ن"),
           String(words[i].skeleton.dropLast()) + words[i + 1].skeleton == expected {
            return (2, 1, true)
        }
        return nil
    }

    /// Letter pairs the streaming model confuses (its CER is ~0.7%, so a hit is nearly always the model, not the
    /// reciter). From its eval transcripts (ز/ذ, ز/س, ث/ف, ج/ش, د/ذ, د/ج) and live sessions (ن/ل, ن/د, ن/ر, م/ب, خ/ف).
    private static let confusableLetters: Set<String> = {
        let pairs = ["نل", "نر", "لر", "ند", "مب", "زذ", "زس", "ثف", "ثس", "جش", "خف", "خك", "دذ", "دج", "هح", "عخ"]
        return Set(pairs.flatMap { [$0, String($0.reversed())] })
    }()

    /// Same word but for one letter the model confuses, in a word of 4+ letters (short
    /// words are too often a different word: لا/ما).
    static func differsByConfusableLetter(_ heard: String, _ expected: String) -> Bool {
        let h = Array(heard), e = Array(expected)
        guard e.count >= 4, !heard.contains(" ") else { return false }
        if h.count == e.count {
            let diff = zip(h, e).enumerated().filter { $0.element.0 != $0.element.1 }
            guard diff.count == 1, let d = diff.first else { return false }
            return confusableLetters.contains(String([d.element.0, d.element.1]))
        }
        return false
    }

    /// Whisper's orthography routinely drops/adds a long-vowel letter
    /// (ا و ي) of a word it heard correctly ("تنزل" for "تنزيل"). A
    /// single such letter's difference in a 4+ letter word is the ASR's
    /// spelling, not a different word - treated as a match without
    /// tashkeel judgement (the diacritics of a misspelt word are noise).
    static func differsOnlyByLongVowelLetter(_ heard: String, _ expected: String) -> Bool {
        let h = Array(heard), e = Array(expected)
        guard max(h.count, e.count) >= 4, abs(h.count - e.count) == 1 else { return false }
        let (long, short) = h.count > e.count ? (h, e) : (e, h)
        for skip in long.indices where ["ا", "و", "ي"].contains(long[skip]) {
            var candidate = long
            candidate.remove(at: skip)
            if candidate == short { return true }
        }
        return false
    }

    static func foldSad(_ s: String) -> String {
        // by scalar: a ص carrying a harakah is one Character, which a String-level replace would not match
        String(String.UnicodeScalarView(s.unicodeScalars.map { $0.value == 0x0635 ? Unicode.Scalar(0x0633)! : $0 }))
    }

    static func differsOnlyByFinalAlif(_ a: String, _ b: String) -> Bool {
        let (long, short) = a.count > b.count ? (a, b) : (b, a)
        return long.count == short.count + 1 && long.hasSuffix("ا") && long.dropLast() == short
    }

    /// The ASR often omits the alif that carries tanween-fatha ("أَجَلً"): the fathatan itself is what is compared.
    private static func foldTanweenAlif(_ s: String) -> String {
        let u = Array(s.unicodeScalars)
        guard u.count >= 2, u[u.count - 1].value == 0x0627, u[u.count - 2].value == 0x064B else { return s }
        return String(String.UnicodeScalarView(u.dropLast()))
    }

    private func tashkeelAcceptable(
        _ words: [ObservedWord], at i: Int, observed: Int, expected: Int, flat: [FlatWord], atPause: Bool
    ) -> Bool {
        if expected == 1, MuqattaatFolding.isOpener(flat[cursor]) { return true }
        let heard = Self.foldTanweenAlif(foldTaMarbutaForComparison(Self.foldSad(words[i..<(i + observed)].map(\.tashkeel).joined())))
        // No diacritics at all = the ASR gave no tashkeel evidence for this
        // word; that's not a diff, so it can't halt.
        guard heard.unicodeScalars.contains(where: { (0x064B...0x0652).contains($0.value) }) else { return true }
        let target = flat[cursor..<(cursor + expected)]
        // Each spelling with and without its unpronounced final alif.
        let spellings = [target.map(\.groundTruth), target.map(\.groundTruthAlt)].flatMap { gt in
            [gt, zip(gt, target).map { $1.silentFinalAlif ? String($0.dropLast()) : $0 }]
        }.map { $0.joined() }
        let candidates = spellings.map { Self.foldTanweenAlif(foldTaMarbutaForComparison(Self.foldSad($0))) }
        if candidates.contains(heard) { return true }
        if atPause {
            // Pausing on a word is said with sukun regardless of the written final harakah; a paused tanween
            // fatha is a long a (عَلِيمًا -> عَلِيمَا).
            let h = Self.stripFinalHaraka(heard)
            let hMadd = Self.endsWith(heard, 0x064E, 0x0627) ? Self.stripFinalHaraka(String(heard.unicodeScalars.dropLast(2))) : nil
            return zip(spellings, candidates).contains { raw, gt in
                h == Self.stripFinalHaraka(gt) || (hMadd != nil && Self.endsWith(raw, 0x064B, 0x0627) && hMadd == Self.stripFinalHaraka(gt))
            }
        }
        return false
    }

    private static func endsWith(_ s: String, _ a: UInt32, _ b: UInt32) -> Bool {
        s.unicodeScalars.suffix(2).map(\.value) == [a, b]
    }

    /// Drops the final letter's harakah/sukun (and its shadda: a paused doubled letter is hard to hear). Marks are
    /// in canonical order, so a shadda follows the harakah (قُّ is ق + damma + shadda).
    static func stripFinalHaraka(_ s: String) -> String {
        var scalars = Array(s.unicodeScalars)
        while let last = scalars.last, (0x064B...0x0652).contains(last.value) {
            scalars.removeLast()
        }
        return String(String.UnicodeScalarView(scalars))
    }

    /// Where already-recited text (or F itself) is being repeated from, if
    /// the next words match a run of ≥ `relocationMinRun` there.
    private func relocationTarget(_ words: [ObservedWord], at i: Int, flat: [FlatWord]) -> Int? {
        let upper = min(frontier, flat.count - 1)
        guard start <= upper else { return nil }
        var best: (run: Int, index: Int)?
        for m in start...upper where flat[m].skeleton == words[i].skeleton {
            var run = 1
            while i + run < words.count, m + run < flat.count, words[i + run].skeleton == flat[m + run].skeleton { run += 1 }
            if run >= strictness.relocationMinRun, run >= (best?.run ?? 0) { best = (run, m) }
        }
        return best?.index
    }

    /// At the frontier, a word that isn't the expected one: an attempt at
    /// it (near-miss), a later word (skip), or unrelated speech (nil).
    private func classifyMismatch(_ word: ObservedWord, cursor c: Int, flat: [FlatWord]) -> (HaltReason, ahead: Int)? {
        for ahead in 1...3 where c + ahead < flat.count && flat[c + ahead].skeleton == word.skeleton {
            return (.skippedWord, ahead)
        }
        let expected = flat[c].skeleton
        let limit = min(strictness.wrongWordEditDistance, max(1, expected.count / 3))
        if Self.editDistance(word.skeleton, expected) <= limit { return (.wrongWord, 1) }
        return nil
    }

    private func basmalaLength(_ words: [ObservedWord], at i: Int, flat: [FlatWord]) -> Int? {
        let e = flat[cursor]
        guard e.wordIndexInAyah == 0, e.ayahNumber == 1, e.surah != 1, e.surah != 9 else { return nil }
        var n = 0
        while n < Self.basmala.count, i + n < words.count, words[i + n].skeleton == Self.basmala[n] { n += 1 }
        guard n >= 2 else { return nil }
        // ASR spells later basmala words variably ("الرحمان"): swallow
        // near-misses too.
        while n < Self.basmala.count, i + n < words.count,
              Self.editDistance(words[i + n].skeleton, Self.basmala[n]) <= 2 { n += 1 }
        return n
    }

    static func editDistance(_ a: String, _ b: String) -> Int {
        let x = Array(a), y = Array(b)
        if x.isEmpty { return y.count }
        if y.isEmpty { return x.count }
        var prev = Array(0...y.count)
        for i in 1...x.count {
            var cur = [i] + Array(repeating: 0, count: y.count)
            for j in 1...y.count {
                cur[j] = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (x[i - 1] == y[j - 1] ? 0 : 1))
            }
            prev = cur
        }
        return prev[y.count]
    }
}
