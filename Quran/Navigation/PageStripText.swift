import Foundation

/// The strip's and the index's words (#205), in the language's own bundle so both languages are testable. Page numbers are
/// Arabic-Indic, as on the mushaf page itself; every other number follows Settings > Numbers.
nonisolated struct PageStripText {
    var text: HistoryText
    var names: [Int: SurahInfo] = SurahNames.all

    init(language: AppLanguage, digits: DigitStyle) { text = HistoryText(language: language, digits: digits) }

    var isArabic: Bool { text.language == .arabic }
    func s(_ key: String.LocalizationValue) -> String { text.s(key) }
    func num(_ n: Int) -> String { text.num(n) }
    func pageDigits(_ n: Int) -> String { text.num(n, Locale(identifier: "ar@numbers=arab")) }

    func surah(_ number: Int) -> String { (isArabic ? names[number]?.arabic : names[number]?.transliteration) ?? num(number) }
    func surahDetail(_ surah: PageIndex.Surah) -> String {
        let verses = s("\(num(surah.verseCount)) verses")
        guard !isArabic, let meaning = names[surah.number]?.translation else { return verses }
        return "\(meaning) · \(verses)"
    }
    func juz(_ n: Int) -> String { s("Juz \(num(n))") }
    func rub(_ rub: PageIndex.Rub) -> String {
        let hizb = num(rub.hizb)
        switch rub.quarter {
        case 0: return s("Hizb \(hizb)")
        case 1: return s("¼ Hizb \(hizb)")
        case 2: return s("½ Hizb \(hizb)")
        default: return s("¾ Hizb \(hizb)")
        }
    }
    func place(surah number: Int, ayah: Int) -> String { "\(surah(number)) \(num(ayah))" }

    /// "Al-Ahqaf" and "Juz 26 · Hizb 51", for the label over the strip.
    func caption(page: Int, index: PageIndex) -> (surah: String, rest: String) {
        let r = index.rub(onPage: page)
        return (surah(index.surah(onPage: page).number), "\(juz(r.juz)) · \(rub(r))")
    }

    /// VoiceOver's name for a thumbnail: the page, and what starts on it.
    func thumbnailLabel(page: Int, index: PageIndex) -> String {
        var parts = [s("Page \(num(page))")]
        for mark in index.marks(page: page) {
            if let n = mark.surah { parts.append(s("Surah \(surah(n)) starts")) }
            if let r = mark.rub { parts.append(rub(r)) }
        }
        return parts.joined(separator: isArabic ? "، " : ", ")
    }
}
