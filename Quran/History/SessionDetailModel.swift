import Foundation

/// What the Session detail screen (#37) shows for one saved session, worked out from the record alone. Pure: no Quran text is
/// built here, only word positions (`flat` indices) that the view draws from the page SVGs.
nonisolated struct SessionDetail: Equatable {
    struct Mistake: Equatable, Identifiable {
        var flat: Int
        var reason: MistakeInfo.Reason
        /// The reader marked this red word as said right (#66): shown green, not counted.
        var markedCorrect: Bool
        /// The word heard, when it is itself a word of the mushaf near this one (so it can be drawn from the page). nil = nothing
        /// heard, or something that is not a mushaf word (never drawn as typed text).
        var heardFlat: Int?
        /// True when something was heard (even if it cannot be drawn).
        var heardSomething: Bool
        var id: Int { flat }
    }

    /// The mistakes of one verse, in reading order.
    struct Group: Equatable, Identifiable {
        var surah: Int
        var ayah: Int
        var mistakes: [Mistake]
        var id: Int { surah * 1000 + ayah }
    }

    /// One word of the ASR transcript, tinted by how the word it settled ended.
    struct Heard: Equatable, Identifiable {
        enum Tone: Equatable { case matched, wrong, skipped }
        var id: Int
        var text: String
        var tone: Tone
        var audioOffset: Double?
    }

    var percent: Int
    /// Empty = no transcript saved (session older than schema 3).
    var transcript: [Heard] = []
    /// Red words not marked correct, and those that were.
    var open: Int
    var markedCorrect: Int
    /// Words the session covered. Duration is kept in the record but is never shown.
    var words: Int
    var hasRecording: Bool
    var groups: [Group]

    /// How far either side of a wrong word the heard word is looked for among the mushaf's words.
    static let heardWindow = 4

    init(record: SessionRecord, database: QuranDatabase) {
        let count = database.flatWords.count
        let marked = Set(record.words.filter(\.markedCorrect).map(\.flat))
        var seen = Set<Int>(), items: [Mistake] = []
        for m in record.mistakes.sorted(by: { $0.flat < $1.flat }) where database.flatWords.indices.contains(m.flat) && seen.insert(m.flat).inserted {
            let word = database.flatWords[m.flat]
            let heard = (m.heard ?? "").trimmingCharacters(in: .whitespaces)
            func same(_ w: FlatWord) -> Bool { ArabicMatch.sameLetters(heard, w.rawWord) || ArabicMatch.sameLetters(heard, w.rawWordAlt) }
            var reason = MistakeInfo.Reason.wrongWord
            var heardFlat: Int?
            if m.type == .revealed { reason = .hinted }
            else if m.type != .wrong || heard.isEmpty { reason = .skipped }
            else if same(word) { reason = .vowelMarks }
            else {
                heardFlat = (max(0, m.flat - Self.heardWindow)...min(count - 1, m.flat + Self.heardWindow)).first { $0 != m.flat && same(database.flatWords[$0]) }
            }
            items.append(Mistake(flat: m.flat, reason: reason, markedCorrect: marked.contains(m.flat), heardFlat: heardFlat,
                                 heardSomething: reason != .skipped && reason != .hinted))
        }
        let types = Dictionary(record.mistakes.map { ($0.flat, $0.type) }, uniquingKeysWith: { a, _ in a })
        var settled = Set<Int>()
        transcript = record.heard.enumerated().map { n, h in
            // A later try at a red word that reads right is not red itself.
            let first = settled.insert(h.flat).inserted
            let word = database.flatWords.indices.contains(h.flat) ? database.flatWords[h.flat] : nil
            let retriedRight = !first && word.map { ArabicMatch.compare(h.text, ref: $0.rawWord, alt: $0.rawWordAlt, mode: .stop) == .correct } == true
            let tone: Heard.Tone = marked.contains(h.flat) || retriedRight ? .matched : types[h.flat].map { $0 == .wrong ? .wrong : .skipped } ?? .matched
            return Heard(id: n, text: h.text, tone: tone, audioOffset: h.audioOffset)
        }
        var groups: [Group] = []
        for item in items {
            let w = database.flatWords[item.flat]
            if let last = groups.last, last.surah == w.surah, last.ayah == w.ayahNumber { groups[groups.count - 1].mistakes.append(item) }
            else { groups.append(Group(surah: w.surah, ayah: w.ayahNumber, mistakes: [item])) }
        }
        self.groups = groups
        percent = Int((record.accuracy * 100).rounded())
        open = items.filter { !$0.markedCorrect }.count
        markedCorrect = items.count - open
        words = max(0, record.lastFlat - record.firstFlat + 1)
        hasRecording = record.audioPath != nil
    }

    var isEmpty: Bool { groups.isEmpty }
}

/// How a glyph is coloured: the text colour, green (a mistake the reader marked correct), red (a mistake), or gold (the word being played).
nonisolated enum GlyphTone: Int, Equatable, Hashable { case normal = 0, fixed = 1, red = 2, playing = 3, hinted = 4 }

/// A glyph of the page, named by the page it is drawn on and its SVG id (ids repeat from page to page).
nonisolated struct GlyphRef: Equatable, Hashable {
    var page: Int
    var id: String
    var tone = GlyphTone.normal
}

/// Which page glyphs make up a verse or a word. All positions come from the word maps; no text is typed.
nonisolated enum GlyphPicker {
    /// The glyphs of the whole verse in reading order: each word, then its stop mark. A glyph shared by two words (a fused one)
    /// appears once, in the stronger tone. `tones` maps flat word index to tone; the verse-end mark is added by the page reader.
    static func verse(surah: Int, ayah: Int, tones: [Int: GlyphTone], database: QuranDatabase) -> [GlyphRef] {
        guard let index = database.ayahs.firstIndex(where: { $0.surah == surah && $0.ayahNumber == ayah }) else { return [] }
        let start = database.flatStart(ofAyahIndex: index)
        var out: [GlyphRef] = [], at: [String: Int] = [:]
        func add(_ ref: GlyphRef) {
            let key = "\(ref.page):\(ref.id)"
            if let i = at[key] { if ref.tone.rawValue > out[i].tone.rawValue { out[i].tone = ref.tone }; return }
            at[key] = out.count
            out.append(ref)
        }
        for k in 0..<database.wordMaps[index].slots.count {
            let slot = database.wordMaps[index].slots[k], tone = tones[start + k] ?? .normal
            slot.svgElementIds.forEach { add(GlyphRef(page: slot.page, id: $0, tone: tone)) }
            slot.waqfSvgElementIds.forEach { add(GlyphRef(page: slot.page, id: $0)) }
        }
        return out
    }

    /// The glyphs of one word.
    static func word(flat: Int, tone: GlyphTone, database: QuranDatabase) -> [GlyphRef] {
        guard database.flatWords.indices.contains(flat) else { return [] }
        let slot = database.slot(atFlatIndex: flat)
        return slot.svgElementIds.map { GlyphRef(page: slot.page, id: $0, tone: tone) }
    }

    /// The tone of each mistake word of `mistakes`, by flat index.
    static func tones(_ mistakes: [SessionDetail.Mistake]) -> [Int: GlyphTone] {
        Dictionary(uniqueKeysWithValues: mistakes.map { ($0.flat, $0.markedCorrect ? GlyphTone.fixed : $0.reason == .hinted ? .hinted : .red) })
    }
}

/// The reading position and SVG landmark (the previous verse's end mark, else the verse's first word) for reciting a saved passage again.
nonisolated struct ReciteAgain: Equatable {
    let verse: Int
    let rightPage: Int
    let mark: GlyphRef?

    static func target(firstFlat: Int, singlePage: Bool, database: QuranDatabase,
                       endMarkID: (Int, Int, Int) -> String?) -> Self? {
        guard database.flatWords.indices.contains(firstFlat) else { return nil }
        let index = database.flatWords[firstFlat].ayahIndex
        let ayah = database.ayahs[index]
        let page = ayah.startPage
        let right = !singlePage && page.isMultiple(of: 2) ? page - 1 : page
        let shown = right...(singlePage ? right : right + 1)
        var mark: GlyphRef?
        if ayah.ayahNumber > 1, index > 0 {
            let previous = database.ayahs[index - 1]
            if shown.contains(previous.endPage), let id = endMarkID(previous.surah, previous.ayahNumber, previous.endPage) {
                mark = GlyphRef(page: previous.endPage, id: id)
            }
        }
        // no end mark to ring (verse 1, or the mark is on another spread): ring the verse's first word instead
        if mark == nil, let slot = database.wordMaps[index].slots.first, let id = slot.svgElementIds.first, shown.contains(slot.page) {
            mark = GlyphRef(page: slot.page, id: id)
        }
        return Self(verse: ayah.ayahNumber, rightPage: right, mark: mark)
    }
}
