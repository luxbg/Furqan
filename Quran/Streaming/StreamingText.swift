import Foundation

/// Arabic text helpers for the streaming engine (port of scripts/streaming/text.py).
/// `skeleton` = `normalizeArabicSkeleton`, `tashkeel` = `normalizeGroundTruthTashkeel`.
nonisolated enum StreamingText {
    static func skeleton(_ s: String) -> String { normalizeArabicSkeleton(s) }
    static func tashkeel(_ s: String) -> String { normalizeGroundTruthTashkeel(s) }

    static func isWord(_ s: String) -> Bool { !skeleton(s).isEmpty }

    static func splitWords(_ text: String) -> [String] {
        text.split(whereSeparator: { $0.isWhitespace }).map(String.init).filter(isWord)
    }

    /// Any n-gram (n <= 3) repeated 3+ times consecutively.
    static func hasLoop(_ words: [String], maxN: Int = 3, reps: Int = 3) -> Bool {
        for n in 1...maxN {
            guard words.count >= n * reps else { continue }
            for i in 0...(words.count - n * reps) {
                let g = Array(words[i..<(i + n)])
                if (1..<reps).allSatisfy({ r in Array(words[(i + r * n)..<(i + (r + 1) * n)]) == g }) { return true }
            }
        }
        return false
    }

    /// True when every character is Arabic script (plus common punctuation): the model is Arabic-only, so
    /// Latin/other script means a degenerate decode.
    static func isArabicOnly(_ word: String) -> Bool {
        let punct = Set(".,:;!?\u{060C}\u{061B}\u{061F}\"'()[]-".unicodeScalars)
        return word.unicodeScalars.allSatisfy {
            (0x0600...0x06FF).contains($0.value) || punct.contains($0) || [0x200C, 0x200D, 0x200F].contains($0.value)
        }
    }

    /// Absurdly long or internally repeating word ("زدنننننن...").
    static func isDegenerateWord(_ word: String) -> Bool {
        let sk = Array(skeleton(word).unicodeScalars)
        if sk.count > 16 { return true }
        // some unit of length 1... repeated 5+ times in a row (regex `(.+?)\1{4,}`)
        guard sk.count >= 5 else { return false }
        for start in 0..<sk.count {
            for unit in 1...max(1, (sk.count - start) / 5) {
                guard start + unit * 5 <= sk.count else { break }
                let g = sk[start..<(start + unit)]
                var ok = true
                for r in 1..<5 where sk[(start + r * unit)..<(start + (r + 1) * unit)] != g { ok = false; break }
                if ok { return true }
            }
        }
        return false
    }

    /// [(token bytes, p)] -> [(word, min token prob)]. A token with a leading space starts a new word. A letter
    /// split over two byte-level tokens only becomes valid UTF-8 once the bytes are re-joined.
    static func tokensToWords(_ tokens: [StreamingToken]) -> [(word: String, p: Float)] {
        var words: [(bytes: [UInt8], p: Float)] = []
        for t in tokens {
            if t.bytes.first == 0x20 || words.isEmpty {
                words.append((Array(t.bytes.drop(while: { $0 == 0x20 })), t.p))
            } else {
                words[words.count - 1].bytes += t.bytes
                words[words.count - 1].p = min(words[words.count - 1].p, t.p)
            }
        }
        return words
            .map { (String(decoding: $0.bytes, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines), $0.p) }
            .filter { isWord($0.0) }
    }

    /// Letter + its diacritics, tashkeel-normalised: the unit two passes must agree on.
    static func clusters(_ word: String) -> [String] {
        var out: [String] = []
        for scalar in tashkeel(word).unicodeScalars {
            if isMark(scalar), !out.isEmpty { out[out.count - 1].unicodeScalars.append(scalar) } else { out.append(String(scalar)) }
        }
        return out
    }

    /// The first n letter clusters of `word` as written (not normalised).
    static func joinClusters(_ word: String, _ n: Int) -> String {
        var out = String.UnicodeScalarView(), k = 0
        for scalar in word.unicodeScalars {
            if !isMark(scalar) {
                if k == n { break }
                k += 1
            }
            out.append(scalar)
        }
        return String(out)
    }

    private static func isMark(_ s: Unicode.Scalar) -> Bool {
        switch s.properties.generalCategory {
        case .nonspacingMark, .spacingMark, .enclosingMark: return true
        default: return false
        }
    }

    /// difflib.SequenceMatcher(None, a, b).ratio() (no junk heuristic: words are short).
    static func similarity(_ a: String, _ b: String) -> Double {
        let x = Array(a.unicodeScalars), y = Array(b.unicodeScalars)
        guard !x.isEmpty || !y.isEmpty else { return 1 }
        return 2 * Double(matches(x[...], y[...])) / Double(x.count + y.count)
    }

    private static func matches(_ a: ArraySlice<Unicode.Scalar>, _ b: ArraySlice<Unicode.Scalar>) -> Int {
        guard !a.isEmpty, !b.isEmpty else { return 0 }
        // longest common block, earliest in a then in b (difflib's tie-break)
        var best = 0, bi = 0, bj = 0
        var prev = [Int](repeating: 0, count: b.count + 1)
        for (i, ca) in a.enumerated() {
            var cur = [Int](repeating: 0, count: b.count + 1)
            for (j, cb) in b.enumerated() where ca == cb {
                cur[j + 1] = prev[j] + 1
                if cur[j + 1] > best { best = cur[j + 1]; bi = i - best + 1; bj = j - best + 1 }
            }
            prev = cur
        }
        guard best > 0 else { return 0 }
        let a0 = a.startIndex, b0 = b.startIndex
        return best
            + matches(a[a0..<(a0 + bi)], b[b0..<(b0 + bj)])
            + matches(a[(a0 + bi + best)...], b[(b0 + bj + best)...])
    }
}
