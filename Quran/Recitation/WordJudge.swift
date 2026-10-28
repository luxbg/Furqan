import Foundation

/// One word heard by the ASR: skeleton (L0, for locating) and tashkeel-normalized (L1, for strict compare) forms.
struct ObservedWord: Equatable {
    let skeleton: String
    let tashkeel: String
    /// The reciter stopped after this word (a gap in the audio), so its last letter was said with sukun.
    var pauseAfter = false
    /// The model's certainty about this word's final harakah, when it stopped on it (see `WaqfEvidence`).
    var waqf: WaqfEvidence?

    init(skeleton: String, tashkeel: String, pauseAfter: Bool = false, waqf: WaqfEvidence? = nil) {
        self.skeleton = skeleton
        self.tashkeel = tashkeel
        self.pauseAfter = pauseAfter
        self.waqf = waqf
    }

    init(text: String, pauseAfter: Bool = false, waqf: WaqfEvidence? = nil) {
        self.init(skeleton: normalizeArabicSkeleton(text), tashkeel: normalizeGroundTruthTashkeel(text), pauseAfter: pauseAfter, waqf: waqf)
    }
}

enum HaltReason: Equatable {
    /// A near-miss of (or a different word in place of) the expected word.
    case wrongWord
    /// The word was never recited: the reciter went on past it.
    case skippedWord
    /// Right word, wrong (or missing) harakah/shadda/sukun.
    case tashkeel
    /// An extra word was said right before this one.
    case addedWord
}

struct RecitationStrictness {
    /// Judge harakat at all (off: letters only).
    var haltOnTashkeel = true
    /// Strict mode: a mistake at the frontier halts there until the word is recited correctly. Off: the word is
    /// counted (red) and the frontier moves on.
    var haltOnMistake = true
    /// Max skeleton edit distance for a heard word to count as an attempt at the expected word.
    var wrongWordEditDistance = 2
    /// Waqf gate: a final harakah the model wrote at a stop only counts when it is at least this sure of it...
    var waqfSureEmitted: Float = 0.9
    /// ...and gives every acceptable stop ending (sukun, none, the written harakah) at most this.
    var waqfMaxAcceptable: Float = 0.05
}

/// Word-level comparisons of what was heard against the Quran text. Pure, no state.
enum WordJudge {
    struct Match: Equatable {
        let observed: Int
        let expected: Int
        /// Spelling-only match: the ASR's orthography differs, harakat are not judged.
        let loose: Bool
    }

    /// L0 match of observed words at `i` against the expected word at `c`: plain, two observed tokens merged (ASR
    /// split one word), one observed token covering two expected words (rasm fuses what Tanzil spells separately),
    /// muqatta'at letter names, and the ASR's spelling variants. No tolerance for the model's letter mix-ups: any
    /// other letter difference is the reciter's.
    static func match(_ words: [ObservedWord], at i: Int, expected c: Int, flat: [FlatWord]) -> Match? {
        guard i < words.count, c < flat.count else { return nil }
        let expected = flat[c].skeleton
        let w = words[i].skeleton
        if w == expected { return Match(observed: 1, expected: 1, loose: false) }
        let nextHeard: String? = i + 1 < words.count ? words[i + 1].skeleton : nil
        let nextExpected: String? = c + 1 < flat.count && flat[c + 1].ayahIndex == flat[c].ayahIndex ? flat[c + 1].skeleton : nil
        if let nextHeard, w + nextHeard == expected { return Match(observed: 2, expected: 1, loose: false) }
        if let nextExpected, w == expected + nextExpected { return Match(observed: 1, expected: 2, loose: false) }
        // Same letters, word boundary in the wrong place ("الحم دلله"). Harakat are still judged, on the joined pair.
        if let nextHeard, let nextExpected, w + nextHeard == expected + nextExpected {
            return Match(observed: 2, expected: 2, loose: false)
        }
        if let n = MuqattaatFolding.letterNameRun(words.map(\.skeleton), at: i), MuqattaatFolding.isOpener(flat[c]),
           MuqattaatFolding.fold(Array(words[i..<(i + n)].map(\.skeleton))).words == [expected] {
            return Match(observed: n, expected: 1, loose: true)
        }
        // A silent final alif (نَسُوا, أَنَا in wasl) the ASR left out because it isn't pronounced.
        if flat[c].silentFinalAlif, w == String(expected.dropLast()) { return Match(observed: 1, expected: 1, loose: false) }
        // The ASR writes ص for a س it heard (قِرْطَاصٍ): same word, spelling only; harakat still judged.
        if foldSad(w) == foldSad(expected) { return Match(observed: 1, expected: 1, loose: false) }
        // A bare trailing alif is the tanween-fatha seat (أَجَلًا vs أَجَلٌ): the harakah is the evidence there, so
        // it is judged, not waved through as spelling.
        if differsOnlyByLongVowelLetter(w, expected) {
            return Match(observed: 1, expected: 1, loose: !differsOnlyByFinalAlif(w, expected))
        }
        // Idgham: a nun assimilated into the next word's ل/ر/م/و/ي is written once (فَإِلَّمْ) but the ASR splits
        // it back out ("فَإِنْ لَمْ").
        if i + 1 < words.count, w.hasSuffix("ن"), String(w.dropLast()) + words[i + 1].skeleton == expected {
            return Match(observed: 2, expected: 1, loose: true)
        }
        return nil
    }

    /// Whether the harakat heard for `m` (at `i`, expected `c`) are right. `atPause`: the reciter stopped after it.
    static func tashkeelAcceptable(
        _ words: [ObservedWord], at i: Int, match m: Match, expected c: Int, flat: [FlatWord], atPause: Bool,
        strictness: RecitationStrictness
    ) -> Bool {
        if m.loose || !strictness.haltOnTashkeel { return true }
        if m.expected == 1, MuqattaatFolding.isOpener(flat[c]) { return true }
        let heard = foldTanweenAlif(foldTaMarbutaForComparison(foldSad(words[i..<(i + m.observed)].map(\.tashkeel).joined())))
        // No diacritics at all = the ASR gave no tashkeel evidence for this word; that's not a diff.
        guard heard.unicodeScalars.contains(where: { isMark($0) }) else { return true }
        let spellings = spellings(flat[c..<(c + m.expected)])
        let candidates = spellings.map { foldTanweenAlif(foldTaMarbutaForComparison(foldSad($0))) }
        if candidates.contains(heard) { return true }
        guard atPause else { return false }
        // Pausing on a word is said with sukun regardless of the written final harakah; a paused tanween fatha is
        // a long a (عَلِيمًا -> عَلِيمَا).
        let h = stripFinalHaraka(heard)
        let hMadd = endsWith(heard, 0x064E, 0x0627) ? stripFinalHaraka(String(heard.unicodeScalars.dropLast(2))) : nil
        let onlyFinalDiffers = zip(spellings, candidates).contains { raw, gt in
            h == stripFinalHaraka(gt) || (hMadd != nil && endsWith(raw, 0x064B, 0x0627) && hMadd == stripFinalHaraka(gt))
        }
        guard onlyFinalDiffers else { return false }
        // Only the final harakah differs: the model writes a near-random harakah on a stopped word, so it only
        // counts when the model is sure of it and gives every acceptable ending almost nothing.
        guard heard.unicodeScalars.last.map(isMark) == true, let waqf = words[i + m.observed - 1].waqf else { return true }
        // acceptable at a stop: sukun, no mark, the written harakah (a written tanween fatha also as plain fatha)
        var acceptable: Set<UInt32> = [0, 0x0652]
        for raw in spellings {
            guard let mark = finalHarakah(foldTanweenAlif(raw)) else { continue }
            acceptable.insert(mark)
            if mark == 0x064B { acceptable.insert(0x064E) }
        }
        let best = acceptable.map(waqf.probability).max() ?? 0
        return !(waqf.probability(waqf.emitted) >= strictness.waqfSureEmitted && best <= strictness.waqfMaxAcceptable)
    }

    /// A cut-off start of the expected word ("الرَّحْ" before "الرَّحِيمِ"): its letters are a strict prefix.
    static func isFragment(_ word: ObservedWord, of expected: FlatWord) -> Bool {
        !word.skeleton.isEmpty && word.skeleton.count < expected.skeleton.count && expected.skeleton.hasPrefix(word.skeleton)
    }

    /// The fragment's harakat agree with the word as written. Its last letter's harakah is not judged: the reciter
    /// broke off on it.
    static func fragmentTashkeelAcceptable(_ word: ObservedWord, of expected: FlatWord, strictness: RecitationStrictness) -> Bool {
        guard strictness.haltOnTashkeel else { return true }
        let heard = stripFinalHaraka(foldSad(word.tashkeel))
        guard heard.unicodeScalars.contains(where: { isMark($0) }) else { return true }
        // by scalar: a String prefix compares whole letters-with-marks, and the fragment's last letter has lost its mark
        return [expected.groundTruth, expected.groundTruthAlt].contains { foldSad($0).unicodeScalars.starts(with: heard.unicodeScalars) }
    }

    /// Heard word close enough to the expected one to be an attempt at it.
    static func isNearMiss(_ word: ObservedWord, of expected: FlatWord, strictness: RecitationStrictness) -> Bool {
        let limit = min(strictness.wrongWordEditDistance, max(1, expected.skeleton.count / 3))
        return editDistance(word.skeleton, expected.skeleton) <= limit
    }

    // MARK: - Exempt phrases

    enum Phrase: CaseIterable {
        case istiadha, basmala, sadaqa

        var words: [String] {
            switch self {
            case .istiadha: ["اعوذ", "بالله", "من", "الشيطان", "الرجيم"]
            case .basmala: ["بسم", "الله", "الرحمن", "الرحيم"]
            case .sadaqa: ["صدق", "الله", "العظيم"]
            }
        }
    }

    enum PhraseMatch: Equatable {
        case length(Int)
        /// The words so far start the phrase; more are needed to tell.
        case needMore
    }

    /// Isti'adha / basmala / "sadaqa Allah" at `i`: two exact words, then near-misses (the ASR spells later words
    /// variably: "الرحمان"). `end`: no more words will follow.
    static func phrase(_ phrase: Phrase, in words: [ObservedWord], at i: Int, end: Bool) -> PhraseMatch? {
        let target = phrase.words
        var n = 0
        while n < target.count, i + n < words.count,
              n < 2 ? words[i + n].skeleton == target[n] : editDistance(words[i + n].skeleton, target[n]) <= 2 {
            n += 1
        }
        let more = !end && i + n == words.count && n < target.count
        if n >= 2 { return more ? .needMore : .length(n) }
        return n == 1 && more ? .needMore : nil
    }

    // MARK: - Spelling helpers

    /// Each Tanzil spelling of `words` joined, with and without its unpronounced final alifs.
    static func spellings(_ words: ArraySlice<FlatWord>) -> [String] {
        [words.map(\.groundTruth), words.map(\.groundTruthAlt)].flatMap { gt in
            [gt, zip(gt, words).map { $1.silentFinalAlif ? String($0.dropLast()) : $0 }]
        }.map { $0.joined() }
    }

    /// Whisper's orthography routinely drops/adds a long-vowel letter (ا و ي) of a word it heard correctly ("تنزل"
    /// for "تنزيل"). A single such letter's difference in a 4+ letter word is spelling, not a different word.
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
    static func foldTanweenAlif(_ s: String) -> String {
        let u = Array(s.unicodeScalars)
        guard u.count >= 2, u[u.count - 1].value == 0x0627, u[u.count - 2].value == 0x064B else { return s }
        return String(String.UnicodeScalarView(u.dropLast()))
    }

    private static func isMark(_ s: Unicode.Scalar) -> Bool { (0x064B...0x0652).contains(s.value) }

    /// The last letter's harakah/sukun/tanween (its shadda aside), if it has one.
    static func finalHarakah(_ s: String) -> UInt32? {
        s.unicodeScalars.reversed().prefix { isMark($0) }.first { $0.value != 0x0651 }?.value
    }

    private static func endsWith(_ s: String, _ a: UInt32, _ b: UInt32) -> Bool {
        s.unicodeScalars.suffix(2).map(\.value) == [a, b]
    }

    /// Drops the final letter's harakah/sukun (and its shadda: a paused doubled letter is hard to hear). Marks are
    /// in canonical order, so a shadda follows the harakah (قُّ is ق + damma + shadda).
    static func stripFinalHaraka(_ s: String) -> String {
        var scalars = Array(s.unicodeScalars)
        while let last = scalars.last, isMark(last) { scalars.removeLast() }
        return String(String.UnicodeScalarView(scalars))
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
