import Foundation

nonisolated enum CompareMode: Equatable {
    case connected, stop, provisionalEnd
}

nonisolated enum CompareResult: Equatable {
    case correct, pending, mistake
}

/// A pair of letters the model confuses and we forgive, in either direction.
nonisolated struct LetterConfusion: Hashable {
    let a: Character
    let b: Character
}

/// One letter and its marks, after normalisation. A word is an array of these.
nonisolated struct LetterCluster: Equatable {
    enum Vowel: Equatable {
        case fatha, damma, kasra, sukun, fathatan, dammatan, kasratan
    }

    var letter: Unicode.Scalar
    var vowel: Vowel?
    var shadda = false
    /// Written as a dagger alef. The model usually leaves it out (إِلَٰهَكُمْ heard as إِلَهَكُمْ).
    var isDagger = false

    /// Hamza on any seat. Its seat is kept in `letter`, and only decides when a vowel is missing.
    var isHamza: Bool { ["\u{0621}", "\u{0623}", "\u{0624}", "\u{0625}", "\u{0626}"].contains(letter) }
}

/// Tashkeel-aware comparison of a heard word with a reference word.
nonisolated enum ArabicMatch {
    private static let alef: Unicode.Scalar = "\u{0627}"
    private static let alefMaksura: Unicode.Scalar = "\u{0649}"
    private static let ya: Unicode.Scalar = "\u{064A}"
    private static let taMarbuta: Unicode.Scalar = "\u{0629}"
    private static let ha: Unicode.Scalar = "\u{0647}"

    static func parse(_ word: String) -> [LetterCluster] {
        var out: [LetterCluster] = []
        for scalar in word.precomposedStringWithCanonicalMapping.unicodeScalars {
            switch scalar.value {
            case 0x0640, 0x06D6...0x06ED: continue
            case 0x064E: mark(&out, .fatha)
            case 0x064F: mark(&out, .damma)
            case 0x0650: mark(&out, .kasra)
            case 0x0652: mark(&out, .sukun)
            case 0x064B: mark(&out, .fathatan)
            case 0x064C: mark(&out, .dammatan)
            case 0x064D: mark(&out, .kasratan)
            case 0x0651: if !out.isEmpty { out[out.count - 1].shadda = true }
            case 0x0670: if out.last?.letter != alefMaksura { out.append(LetterCluster(letter: alef, isDagger: true)) }
            case 0x0671: out.append(LetterCluster(letter: alef))
            case 0x0621...0x064A: out.append(LetterCluster(letter: scalar))
            default: continue  // the text separates some waqf marks with a no-break space
            }
        }
        return out
    }

    private static func mark(_ word: inout [LetterCluster], _ vowel: LetterCluster.Vowel) {
        if !word.isEmpty { word[word.count - 1].vowel = vowel }
    }

    /// The two-word spelling of a word written with a doubled letter that stands for a nun (or meem) merged into the next word:
    /// أَلَّا → أَنْلَا, مِمَّا → مِنْمَا, عَمَّا → عَنْمَا, أَمَّن → أَمْمَن, فَإِلَّمْ → فَإِنْلَمْ. Nil for any other word.
    static func unmerged(_ word: [LetterCluster]) -> [LetterCluster]? {
        func scalar(_ v: UInt32) -> Unicode.Scalar { Unicode.Scalar(v)! }
        let hamzaAlef = scalar(0x0623), lam = scalar(0x0644), meem = scalar(0x0645), ain = scalar(0x0639), fa = scalar(0x0641), nun = scalar(0x0646)
        let hamzaBelow = scalar(0x0625)
        var w = word
        func split(at i: Int, adding letter: Unicode.Scalar) -> [LetterCluster]? {
            guard w.indices.contains(i), w[i].shadda else { return nil }
            w[i].shadda = false
            w.insert(LetterCluster(letter: letter, vowel: .sukun), at: i)
            return w
        }
        guard w.count >= 2 else { return nil }
        if w.count >= 3, w[0].letter == fa, w[1].letter == hamzaBelow, w[2].letter == lam { return split(at: 2, adding: nun) }
        switch (w[0].letter, w[1].letter) {
        case (hamzaAlef, lam) where w.count >= 3: return split(at: 1, adding: nun)
        case (hamzaAlef, meem): return split(at: 1, adding: meem)
        case (ain, meem), (meem, meem):
            w[0].shadda = false
            return split(at: 1, adding: nun)
        default: return nil
        }
    }

    /// Two words said as one, the nun (or meem) of the first assimilated into the lam or meem that starts the second:
    /// أَنْ + لَا → أَلَّا, مِنْ + مَا → مِمَّا, أَمْ + مَنْ → أَمَّنْ. Nil when the pair does not merge.
    static func merged(_ first: [LetterCluster], _ second: [LetterCluster]) -> [LetterCluster]? {
        guard let last = first.last, last.vowel == .sukun, !last.shadda, let head = second.first, !head.shadda,
              (last.letter == "\u{0646}" && (head.letter == "\u{0644}" || head.letter == "\u{0645}"))
                || (last.letter == "\u{0645}" && head.letter == "\u{0645}") else { return nil }
        var rest = second
        rest[0].shadda = true
        return first.dropLast() + rest
    }

    /// `word` as written, plus without its dagger alefs if it has any.
    static func forms(_ word: String) -> [[LetterCluster]] {
        let parsed = parse(word)
        return parsed.contains(where: \.isDagger) ? [parsed, parsed.filter { !$0.isDagger }] : [parsed]
    }

    /// Passes if `heard` passes against either `ref` or `alt`.
    static func compare(_ heard: String, ref: String, alt: String? = nil, mode: CompareMode,
                        whitelist: [LetterConfusion] = []) -> CompareResult {
        let refs = forms(ref) + (alt.map(forms) ?? [])
        return compare(parse(heard), refs: refs, mode: mode, whitelist: whitelist)
    }

    static func compare(_ heard: [LetterCluster], refs: [[LetterCluster]], mode: CompareMode,
                        whitelist: [LetterConfusion] = []) -> CompareResult {
        var best = CompareResult.mistake
        for ref in refs {
            switch compareOne(heard, ref, mode, whitelist) {
            case .correct: return .correct
            case .pending: best = .pending
            case .mistake: break
            }
        }
        return best
    }

    private static func compareOne(_ heard: [LetterCluster], _ ref: [LetterCluster], _ mode: CompareMode,
                                   _ whitelist: [LetterConfusion]) -> CompareResult {
        switch mode {
        case .connected:
            return exact(heard, ref, whitelist) ? .correct : .mistake
        case .stop:
            // A stop drops the final vowel, but another vowel clearly said (وَسَبْعَ for وَسَبْعِ) is still wrong.
            return stopForm(heard, ref, whitelist) && !finalVowelDiffers(heard, ref) ? .correct : .mistake
        case .provisionalEnd:
            if exact(heard, ref, whitelist) { return .correct }
            return stopForm(heard, ref, whitelist) ? .pending : .mistake
        }
    }

    private static func exact(_ heard: [LetterCluster], _ ref: [LetterCluster], _ whitelist: [LetterConfusion]) -> Bool {
        guard heard.count == ref.count, !heard.isEmpty else { return false }
        for i in heard.indices {
            guard sameLetter(heard, ref, i, whitelist) else { return false }
            if i == heard.count - 1 {
                guard heard[i].shadda == ref[i].shadda, heard[i].vowel == ref[i].vowel else { return false }
            } else if !sameInnerMarks(heard[i], ref[i]) {
                return false
            }
        }
        return true
    }

    /// The heard word ends in an explicit vowel that is not the reference's (tanween counts as its vowel).
    static func finalVowelDiffers(_ heard: [LetterCluster], _ ref: [LetterCluster]) -> Bool {
        func base(_ v: LetterCluster.Vowel?) -> LetterCluster.Vowel? {
            switch v {
            case .fathatan: return .fatha
            case .dammatan: return .damma
            case .kasratan: return .kasra
            default: return v
            }
        }
        // a reference that ends in sukun (مِنْ, لَهُمْ) is read with any vowel before a following alif-lam: nothing to differ from
        guard let h = base(heard.last?.vowel), h != .sukun, let r = base(ref.last?.vowel), r != .sukun else { return false }
        return h != r
    }

    /// At a stop: final marks ignored, tanween fath read as alif, ta marbuta as ha.
    private static func stopForm(_ heard: [LetterCluster], _ ref: [LetterCluster], _ whitelist: [LetterConfusion]) -> Bool {
        let heard = tanweenAsVowel(heard)
        var ref = tanweenAsVowel(ref)
        // مَاءً: tanween fath with no written seat is read with an alif.
        if let last = ref.last, last.vowel == .fathatan, last.letter != taMarbuta, heard.count == ref.count + 1 {
            ref[ref.count - 1].vowel = .fatha
            ref.append(LetterCluster(letter: alef))
        }
        guard heard.count == ref.count, !heard.isEmpty else { return false }
        for i in heard.indices.dropLast() {
            guard sameLetter(heard, ref, i, whitelist), sameInnerMarks(heard[i], ref[i]) else { return false }
        }
        let last = heard.count - 1
        if ref[last].letter == taMarbuta, heard[last].letter == ha { return true }
        return sameLetter(heard, ref, last, whitelist, hamzaMarks: false)
    }

    /// عَلِيمًا / هُدًى: the tanween sits before its written seat; at a stop it is a plain fatha + that seat.
    private static func tanweenAsVowel(_ word: [LetterCluster]) -> [LetterCluster] {
        guard word.count >= 2, word[word.count - 2].vowel == .fathatan,
              word[word.count - 1].letter == alef || word[word.count - 1].letter == alefMaksura
        else { return word }
        var out = word
        out[word.count - 2].vowel = .fatha
        return out
    }

    private static func sameInnerMarks(_ a: LetterCluster, _ b: LetterCluster) -> Bool {
        if a.shadda != b.shadda { return false }
        if a.isHamza, b.isHamza, a.vowel == nil || b.vowel == nil { return true }  // the seat decided already
        return (a.vowel ?? .sukun) == (b.vowel ?? .sukun)
    }

    /// Letters at `i` match. Hamza: seat ignored when both have a vowel, otherwise the seat decides. ى matches ا when
    /// read as alif (after fatha) and ي when read as ya (after kasra); with no vowel before it, either.
    private static func sameLetter(_ a: [LetterCluster], _ b: [LetterCluster], _ i: Int, _ whitelist: [LetterConfusion],
                                   hamzaMarks: Bool = true) -> Bool {
        let x = a[i], y = b[i]
        if x.isHamza, y.isHamza, hamzaMarks {
            let vowels: [LetterCluster.Vowel?] = [nil, .sukun]
            if vowels.contains(x.vowel) || vowels.contains(y.vowel) { return x.letter == y.letter }
            return true
        }
        if x.isHamza, y.isHamza { return true }
        if sameBareLetter(x, y, a, b, i) { return true }
        return whitelist.contains {
            ($0.a == Character(x.letter) && $0.b == Character(y.letter)) || ($0.a == Character(y.letter) && $0.b == Character(x.letter))
        }
    }

    private static func sameBareLetter(_ x: LetterCluster, _ y: LetterCluster, _ a: [LetterCluster], _ b: [LetterCluster], _ i: Int) -> Bool {
        if x.letter == y.letter { return true }
        func maksura(_ other: Unicode.Scalar, _ before: LetterCluster.Vowel?) -> Bool {
            switch other {
            case alef: return before == .fatha || before == .fathatan || before == nil
            case ya: return before == .kasra || before == nil
            default: return false
            }
        }
        // The other side's vowel must agree too, or فَا would pass as فِى.
        let beforeX = i > 0 ? a[i - 1].vowel : nil, beforeY = i > 0 ? b[i - 1].vowel : nil
        if x.letter == alefMaksura { return maksura(y.letter, beforeX) && maksura(y.letter, beforeY) }
        if y.letter == alefMaksura { return maksura(x.letter, beforeX) && maksura(x.letter, beforeY) }
        return false
    }

    /// `w` is a shorter letter-prefix of `ref`, all its marks match, and its last letter has `ref`'s mark, no mark, or sukun.
    static func isFragment(_ w: String, of ref: String, whitelist: [LetterConfusion] = []) -> Bool {
        forms(ref).contains { isFragment(parse(w), of: $0, whitelist: whitelist) }
    }

    static func isFragment(_ w: [LetterCluster], of ref: [LetterCluster], whitelist: [LetterConfusion] = []) -> Bool {
        guard !w.isEmpty, w.count < ref.count else { return false }
        let last = w.count - 1
        for i in 0..<last {
            guard sameLetter(w, ref, i, whitelist), sameInnerMarks(w[i], ref[i]) else { return false }
        }
        guard sameLetter(w, ref, last, whitelist, hamzaMarks: false) else { return false }
        if w[last].shadda, !ref[last].shadda { return false }
        return w[last].vowel == nil || w[last].vowel == .sukun || w[last].vowel == ref[last].vowel
    }

    /// Same letters after normalisation, marks ignored.
    static func sameLetters(_ a: String, _ b: String, whitelist: [LetterConfusion] = []) -> Bool {
        forms(b).contains { sameLetters(parse(a), $0, whitelist: whitelist) }
    }

    static func sameLetters(_ a: [LetterCluster], _ b: [LetterCluster], whitelist: [LetterConfusion] = []) -> Bool {
        guard a.count == b.count, !a.isEmpty else { return false }
        for i in a.indices where !sameLetter(a, b, i, whitelist, hamzaMarks: false) {
            // A stop reads ة as ه, so a repeated stop word still counts as the same word.
            let foldsToHa = i == a.count - 1 && Set([a[i].letter, b[i].letter]) == [taMarbuta, ha]
            if !foldsToHa { return false }
        }
        return true
    }

    /// Equal for any two words `sameLetters` accepts (without a whitelist), so a scan can filter on it.
    /// shortcut: a dagger alef counts as absent, so a heard spelled-out alif (الرَّحْمَانِ) won't lock; add the keyed
    /// form if the model ever writes one.
    static func letterKey(_ word: [LetterCluster]) -> String {
        var out = String.UnicodeScalarView()
        let word = word.filter { !$0.isDagger }
        for (i, cluster) in word.enumerated() {
            var letter = cluster.letter
            if cluster.isHamza { letter = "\u{0621}" }
            if letter == alefMaksura || (i == word.count - 1 && (letter == alef || letter == ya)) { letter = alefMaksura }
            if i == word.count - 1, letter == taMarbuta { letter = ha }
            out.append(letter)
        }
        return String(out)
    }
}
