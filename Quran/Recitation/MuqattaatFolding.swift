import Foundation

/// Reciters pronounce the disconnected letters by name ("الف لام ميم"),
/// while the Quran text spells them as one token ("الم"). Folds runs of 2+
/// consecutive letter-name words back into the written opener so the rest
/// of the pipeline (identification, strict matcher) sees the same string
/// as the database - a small lexicon instead of a leniency hack.
enum MuqattaatFolding {
    /// Skeleton-normalized (hamza/ta-marbuta folded) letter names → letter.
    private static let letterByName: [String: Character] = [
        "الف": "ا", "لام": "ل", "ميم": "م", "صاد": "ص", "را": "ر", "راء": "ر",
        "كاف": "ك", "ها": "ه", "يا": "ي", "عين": "ع", "طا": "ط", "سين": "س",
        "حا": "ح", "قاف": "ق", "نون": "ن",
    ]

    /// Letters that can appear in a written opener token.
    static let openerLetters: Set<Character> = Set(letterByName.values)

    /// True for a database word that is a bare muqatta'at opener (every
    /// letter an opener letter, first word of its ayah) - tashkeel isn't
    /// judged for these, the ASR has no stable way to write them.
    static func isOpener(_ word: FlatWord) -> Bool {
        word.wordIndexInAyah == 0 && word.ayahNumber <= 2
            && word.skeleton.count <= 5 && word.skeleton.allSatisfy { openerLetters.contains($0) }
            && Self.openerSurahs.contains(word.surah)
    }

    private static let openerSurahs: Set<Int> = [
        2, 3, 7, 10, 11, 12, 13, 14, 15, 19, 20, 26, 27, 28, 29, 30, 31, 32, 36, 38, 40, 41, 42, 43, 44, 45, 46, 50, 68,
    ]

    /// Length of the run of 2+ letter-name words at `i` ("الف لام ميم"), if any.
    static func letterNameRun(_ words: [String], at i: Int) -> Int? {
        var j = i
        while j < words.count, letterByName[words[j]] != nil { j += 1 }
        return j - i >= 2 ? j - i : nil
    }

    /// Folds `words` (skeleton-normalized) - returns the folded words and,
    /// for each, the index of the last source word it consumed.
    static func fold(_ words: [String]) -> (words: [String], lastSourceIndex: [Int]) {
        var out: [String] = []
        var last: [Int] = []
        var i = 0
        while i < words.count {
            var j = i
            var letters = ""
            while j < words.count, let letter = letterByName[words[j]] {
                letters.append(letter)
                j += 1
            }
            if j - i >= 2 {
                out.append(letters)
                last.append(j - 1)
                i = j
            } else {
                out.append(words[i])
                last.append(i)
                i += 1
            }
        }
        return (out, last)
    }
}
