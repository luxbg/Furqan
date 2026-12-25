import XCTest
@testable import Quran

/// Session detail (#37): the pure logic (grouping, reasons, states) and the glyph picking, on the real Quran data and the real page SVGs.
final class SessionDetailTests: XCTestCase {
    static let db = QuranDatabase()
    var db: QuranDatabase { Self.db }

    /// Flat index of word `n` (1-based) of surah:ayah.
    private func flat(_ surah: Int, _ ayah: Int, _ n: Int) -> Int {
        db.flatStart(ofAyahIndex: db.ayahs.firstIndex { $0.surah == surah && $0.ayahNumber == ayah }!) + n - 1
    }

    private func strip(_ x: String) -> String {
        String(String.UnicodeScalarView(x.unicodeScalars.filter { !(0x064B...0x065F).contains($0.value) && $0.value != 0x0670 && !(0x06D6...0x06ED).contains($0.value) }))
    }

    private func record(_ mistakes: [MistakeRecord], marked: Set<Int> = [], accuracy: Double = 0.876, audio: String? = "a.m4a") -> SessionRecord {
        SessionRecord(id: 1, date: Date(), firstFlat: flat(32, 1, 1), lastFlat: flat(32, 11, 1), firstPage: 415, lastPage: 415, accuracy: accuracy,
                      durationSeconds: 600, audioPath: audio,
                      words: mistakes.map { WordResult(flat: $0.flat, outcome: .mistake, markedCorrect: marked.contains($0.flat)) }, mistakes: mistakes)
    }

    private func mistake(_ f: Int, heard: String?, _ type: MistakeType = .wrong) -> MistakeRecord {
        MistakeRecord(flat: f, expected: db.flatWords[f].rawWord, heard: heard, type: type)
    }

    func testTranscriptFlowsRightToLeft() {
        let z = CGSize(width: 40, height: 20)
        let (p, h) = FlowLayout.origins(Array(repeating: z, count: 5), width: 100, spacing: 8)  // two per row
        XCTAssertEqual(p.map(\.x), [60, 12, 60, 12, 60])  // word 1 at the right edge, next to its left
        XCTAssertEqual(p.map(\.y), [0, 0, 28, 28, 56])
        XCTAssertEqual(h, 76)
    }

    func testTranscriptTones() {
        let a = flat(32, 1, 1), b = flat(32, 1, 2), c = flat(32, 1, 3)
        var r = record([mistake(b, heard: "x"), mistake(c, heard: nil, .skipped)])
        XCTAssertTrue(SessionDetail(record: r, database: db).transcript.isEmpty)
        r.heard = [HeardWord(flat: a, text: "ا", audioOffset: 1), HeardWord(flat: b, text: "x", audioOffset: nil), HeardWord(flat: c, text: "y", audioOffset: nil)]
        XCTAssertEqual(SessionDetail(record: r, database: db).transcript.map(\.tone), [.matched, .wrong, .skipped])
        r.heard.insert(HeardWord(flat: b, text: db.flatWords[b].rawWord, audioOffset: nil), at: 2)  // said again, right
        r.heard.insert(HeardWord(flat: b, text: "z", audioOffset: nil), at: 2)  // and wrong once more before that
        XCTAssertEqual(SessionDetail(record: r, database: db).transcript.map(\.tone), [.matched, .wrong, .wrong, .matched, .skipped])
        r.words[0].markedCorrect = true
        XCTAssertEqual(SessionDetail(record: r, database: db).transcript.map(\.tone), [.matched, .matched, .matched, .matched, .skipped])
    }

    // MARK: Grouping and reasons

    func testGroupsByVerseInReadingOrder() {
        // given out of order, two in verse 3, one in verse 7
        let d = SessionDetail(record: record([mistake(flat(32, 7, 1), heard: nil, .skipped), mistake(flat(32, 3, 5), heard: nil, .skipped), mistake(flat(32, 3, 2), heard: nil, .skipped)]), database: db)
        XCTAssertEqual(d.groups.map(\.ayah), [3, 7])
        XCTAssertEqual(d.groups[0].mistakes.map(\.flat), [flat(32, 3, 2), flat(32, 3, 5)])
        XCTAssertEqual(d.groups.map(\.surah), [32, 32])
        XCTAssertEqual(d.open, 3)
        XCTAssertFalse(d.isEmpty)
    }

    func testReasons() {
        let f = flat(32, 3, 2), w = db.flatWords[f]
        let skipped = SessionDetail(record: record([mistake(f, heard: nil, .skipped)]), database: db).groups[0].mistakes[0]
        XCTAssertEqual(skipped.reason, .skipped)
        XCTAssertFalse(skipped.heardSomething)
        // same letters, other vowels
        let vowel = SessionDetail(record: record([mistake(f, heard: strip(w.rawWord))]), database: db).groups[0].mistakes[0]
        XCTAssertEqual(vowel.reason, .vowelMarks)
        XCTAssertNil(vowel.heardFlat)
        XCTAssertTrue(vowel.heardSomething)
        // the next word of the verse heard instead: a wrong word that can be drawn from the page
        let next = SessionDetail(record: record([mistake(f, heard: db.flatWords[f + 1].rawWord)]), database: db).groups[0].mistakes[0]
        XCTAssertEqual(next.reason, .wrongWord)
        XCTAssertEqual(next.heardFlat, f + 1)
        // a word from far away is heard, but is not drawn (never typed)
        let far = SessionDetail(record: record([mistake(f, heard: db.flatWords[f + 400].rawWord)]), database: db).groups[0].mistakes[0]
        XCTAssertEqual(far.reason, .wrongWord)
        XCTAssertNil(far.heardFlat)
        XCTAssertTrue(far.heardSomething)
    }

    /// `.revealed` is a hint (#44; the old Reveal button was one too).
    func testRevealedIsAHintAndEmptyHeardIsSkipped() {
        let f = flat(32, 3, 2)
        XCTAssertEqual(SessionDetail(record: record([mistake(f, heard: nil, .revealed)]), database: db).groups[0].mistakes[0].reason, .hinted)
        XCTAssertEqual(SessionDetail(record: record([mistake(f, heard: "  ")]), database: db).groups[0].mistakes[0].reason, .skipped)
    }

    func testDuplicateRowsOfOneWordCountOnce() {
        let f = flat(32, 3, 2)
        let d = SessionDetail(record: record([mistake(f, heard: nil, .skipped), mistake(f, heard: "x")]), database: db)
        XCTAssertEqual(d.groups.flatMap(\.mistakes).count, 1)
        XCTAssertEqual(d.open, 1)
    }

    func testCountsMarkedCorrectScoreAndWords() {
        let a = flat(32, 3, 2), b = flat(32, 3, 5)
        let d = SessionDetail(record: record([mistake(a, heard: nil, .skipped), mistake(b, heard: nil, .skipped)], marked: [b], accuracy: 0.876), database: db)
        XCTAssertEqual(d.open, 1)
        XCTAssertEqual(d.markedCorrect, 1)
        XCTAssertEqual(d.percent, 88)
        XCTAssertEqual(d.words, flat(32, 11, 1) - flat(32, 1, 1) + 1)
        XCTAssertTrue(d.hasRecording)
        XCTAssertTrue(d.groups[0].mistakes[1].markedCorrect)
        XCTAssertFalse(SessionDetail(record: record([], audio: nil), database: db).hasRecording)
    }

    func testNoMistakesIsEmpty() {
        let d = SessionDetail(record: record([]), database: db)
        XCTAssertTrue(d.isEmpty)
        XCTAssertEqual(d.open, 0)
    }

    func testPercentRoundsLikeTheHistoryRow() {
        XCTAssertEqual(SessionDetail(record: record([], accuracy: 0.995), database: db).percent, 100)
        XCTAssertEqual(SessionDetail(record: record([], accuracy: 0.994), database: db).percent, 99)
    }

    // MARK: Glyph picking

    func testVerseGlyphsCoverEveryWordOnceAndColourTheFlaggedOnes() {
        let red = flat(32, 3, 2), fixed = flat(32, 3, 5)
        let refs = GlyphPicker.verse(surah: 32, ayah: 3, tones: [red: .red, fixed: .fixed], database: db)
        XCTAssertEqual(Set(refs.map { "\($0.page):\($0.id)" }).count, refs.count, "a glyph appears once")
        for k in 1...db.ayahs.first(where: { $0.surah == 32 && $0.ayahNumber == 3 })!.groundTruthWords.count {
            for id in db.slot(atFlatIndex: flat(32, 3, k)).svgElementIds { XCTAssertTrue(refs.contains { $0.id == id }, "word \(k) is drawn") }
        }
        for id in db.slot(atFlatIndex: red).svgElementIds { XCTAssertEqual(refs.first { $0.id == id }?.tone, .red) }
        for id in db.slot(atFlatIndex: fixed).svgElementIds { XCTAssertEqual(refs.first { $0.id == id }?.tone, .fixed) }
        XCTAssertEqual(refs.filter { $0.tone == .normal }.count, refs.count - db.slot(atFlatIndex: red).svgElementIds.count - db.slot(atFlatIndex: fixed).svgElementIds.count)
    }

    func testFusedGlyphKeepsTheStrongerTone() {
        // find two neighbouring words sharing a glyph (a fusion)
        var found = false
        for (i, a) in db.ayahs.enumerated() where !found {
            let slots = db.wordMaps[i].slots
            for k in 1..<slots.count where slots[k].svgElementIds == slots[k - 1].svgElementIds && !slots[k].svgElementIds.isEmpty {
                let start = db.flatStart(ofAyahIndex: i)
                let refs = GlyphPicker.verse(surah: a.surah, ayah: a.ayahNumber, tones: [start + k: .red], database: db)
                XCTAssertEqual(refs.first { $0.id == slots[k].svgElementIds[0] }?.tone, .red)
                found = true; break
            }
        }
        XCTAssertTrue(found)
    }

    func testWordGlyphs() {
        let f = flat(32, 3, 2)
        let refs = GlyphPicker.word(flat: f, tone: .red, database: db)
        XCTAssertEqual(refs.map(\.id), db.slot(atFlatIndex: f).svgElementIds)
        XCTAssertTrue(refs.allSatisfy { $0.page == 415 && $0.tone == .red })
        XCTAssertTrue(GlyphPicker.word(flat: -1, tone: .red, database: db).isEmpty)
    }

    // MARK: Page markup

    func testLineGroupIsBalancedAndHoldsTheWord() throws {
        let id = try XCTUnwrap(db.slot(atFlatIndex: flat(32, 3, 2)).svgElementIds.first)
        let line = try XCTUnwrap(PageMarkup.line(containing: id, page: 415))
        XCTAssertTrue(line.id.hasPrefix("md-line-"))
        XCTAssertTrue(line.markup.hasPrefix("<g id=\"\(line.id)\"") && line.markup.hasSuffix("</g>"))
        XCTAssertTrue(line.markup.contains("id=\"\(id)\""))
        XCTAssertEqual(line.markup.components(separatedBy: "<g ").count, line.markup.components(separatedBy: "</g>").count, "groups open and close evenly")
        XCTAssertNil(PageMarkup.line(containing: "md-word-999", page: 415))
    }

    func testEndMarkOfAVerseIsFound() throws {
        let mark = try XCTUnwrap(PageMarkup.endMarkID(surah: 32, ayah: 3, page: 415))
        XCTAssertTrue(mark.hasPrefix("md-aya-mark-"))
        XCTAssertNotNil(PageMarkup.line(containing: mark, page: 415))
        XCTAssertNil(PageMarkup.endMarkID(surah: 99, ayah: 3, page: 415))
    }

    /// Glyphs are the page's own paths: a verse lays out as real shapes, wraps to the width given, and a lone word takes its own size.
    func testGlyphRunLaysOutPagePaths() throws {
        let refs = GlyphPicker.verse(surah: 32, ayah: 3, tones: [:], database: db)
        let wide = GlyphRun(refs, px: 38, width: 600, wraps: true), narrow = GlyphRun(refs, px: 38, width: 200, wraps: true)
        XCTAssertEqual(wide.items.count, refs.count)
        XCTAssertGreaterThan(narrow.size.height, wide.size.height)
        XCTAssertTrue(narrow.items.allSatisfy { $0.rect.minX >= -0.5 && $0.rect.maxX <= 200.5 })
        let word = GlyphRun(GlyphPicker.word(flat: 0, tone: .red, database: db), px: 48, width: 0, wraps: false)
        XCTAssertEqual(word.size.height, 48, accuracy: 0.01)
        XCTAssertGreaterThan(word.size.width, 20)
    }

    func testSVGPathParsesCompactNumbers() {
        let p = SVGPath.parse(ArraySlice(Array("M 1.0,2.0 c .0,.0-.5,-1.0 1.0,1.0 z".utf8)))
        XCTAssertEqual(p.currentPoint.x, 1.0, accuracy: 1e-9)
        XCTAssertEqual(p.boundingBox.maxX, 2.0, accuracy: 1e-9)
    }

    // MARK: Recite again

    private func target(_ flat: Int, singlePage: Bool) throws -> ReciteAgain {
        try XCTUnwrap(ReciteAgain.target(firstFlat: flat, singlePage: singlePage, database: db, endMarkID: PageMarkup.endMarkID))
    }

    func testReciteAgainStartsAtTheVerseOfAMidVerseWord() throws {
        let start = try target(flat(32, 3, 5), singlePage: true)
        XCTAssertEqual(start.verse, 3)
        XCTAssertEqual(start.rightPage, 415)
        XCTAssertEqual(start.mark, GlyphRef(page: 415, id: "md-aya-mark-013"))
    }

    func testReciteAgainRingsTheFirstWordForVerseOne() throws {
        let start = try target(flat(2, 1, 1), singlePage: false)
        XCTAssertEqual(start.verse, 1)
        XCTAssertEqual(start.rightPage, 1)
        XCTAssertEqual(start.mark?.page, 2)
        XCTAssertEqual(start.mark?.id, db.wordMaps[db.flatWords[flat(2, 1, 1)].ayahIndex].slots[0].svgElementIds.first, "verse 1 rings its first word")
    }

    func testReciteAgainOnlyRingsAPreviousPageMarkOnTheSameSpread() throws {
        let first = flat(2, 17, 1)
        let single = try target(first, singlePage: true)
        XCTAssertEqual(single.rightPage, 4)
        XCTAssertEqual(single.mark?.page, 4, "end mark on another page: ring the first word of the verse")
        XCTAssertFalse(single.mark?.id.hasPrefix("md-aya-mark") ?? true)
        let facing = try target(first, singlePage: false)
        XCTAssertEqual(facing.rightPage, 3)
        XCTAssertEqual(facing.mark, GlyphRef(page: 3, id: "md-aya-mark-160"))

        let nextSpread = try target(flat(2, 25, 1), singlePage: false)
        XCTAssertEqual(nextSpread.rightPage, 5)
        XCTAssertFalse(nextSpread.mark?.id.hasPrefix("md-aya-mark") ?? true)
    }

    // MARK: Text

    func testRecordingBannerDistinguishesUnavailableAudioFromNoAudio() {
        for language in AppLanguage.allCases {
            let text = SessionDetailText(language: language)
            XCTAssertEqual(text.recordingBannerTitle(hasAudioPath: true), text.s("This recording could not be played."))
            XCTAssertEqual(text.recordingBannerTitle(hasAudioPath: false), text.s("Saved without audio"))
        }
    }

    func testEveryStringHasAnArabicTranslation() {
        let en = SessionDetailText(language: .english), ar = SessionDetailText(language: .arabic)
        for key in SessionDetailText.keys {
            XCTAssertNotEqual(en.s(key), ar.s(key), "\(key) has no Arabic")
        }
        XCTAssertEqual(ar.reason(.skipped), ar.s("Skipped"))
        XCTAssertNotEqual(en.reason(.wrongWord), ar.reason(.wrongWord))
    }
}

/// Delete session (#41), on a temp store and temp recordings folder only.
final class SessionDeletionTests: XCTestCase {
    private var dir: URL!
    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("del-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    private func save(_ store: SessionStore, audio: String?) throws -> Int64 {
        try store.save(SessionRecord(date: Date(), firstFlat: 10, lastFlat: 20, firstPage: 1, lastPage: 1, accuracy: 0.9, durationSeconds: 5, audioPath: audio,
                                     words: [WordResult(flat: 12, outcome: .mistake)],
                                     mistakes: [MistakeRecord(flat: 12, expected: "x", heard: nil, type: .skipped)]))
    }
    private func touch(_ name: String) throws { try Data("a".utf8).write(to: dir.appendingPathComponent(name)) }
    private func exists(_ name: String) -> Bool { FileManager.default.fileExists(atPath: dir.appendingPathComponent(name).path) }

    func testRemovesRowAndItsRecordingOnly() throws {
        let store = try SessionStore(path: ":memory:")
        try touch("a.m4a"); try touch("b.m4a"); try touch("stranger.txt")
        let a = try save(store, audio: "a.m4a"), b = try save(store, audio: "b.m4a")
        XCTAssertTrue(try SessionDeletion.delete(id: a, store: store, folder: dir))
        XCTAssertNil(try store.session(id: a))
        XCTAssertNotNil(try store.session(id: b))
        XCTAssertFalse(exists("a.m4a"))
        XCTAssertTrue(exists("b.m4a")); XCTAssertTrue(exists("stranger.txt"))
        XCTAssertEqual(try store.sessions().map(\.id), [b])
    }

    func testMissingAudioFileStillDeletesTheRow() throws {
        let store = try SessionStore(path: ":memory:")
        let id = try save(store, audio: "gone.m4a")
        XCTAssertTrue(try SessionDeletion.delete(id: id, store: store, folder: dir))
        XCTAssertNil(try store.session(id: id))
    }

    func testMissingRecordingsFolderStillDeletesTheRow() throws {
        let store = try SessionStore(path: ":memory:")
        let id = try save(store, audio: "gone.m4a")
        XCTAssertTrue(try SessionDeletion.delete(id: id, store: store, folder: dir.appendingPathComponent("missing")))
        XCTAssertNil(try store.session(id: id))
    }

    func testNoRecordingAndNoFolder() throws {
        let store = try SessionStore(path: ":memory:")
        let a = try save(store, audio: nil), b = try save(store, audio: "b.m4a")
        try touch("b.m4a")
        XCTAssertTrue(try SessionDeletion.delete(id: a, store: store, folder: dir))
        XCTAssertTrue(try SessionDeletion.delete(id: b, store: store, folder: nil))   // no folder: row only
        XCTAssertTrue(exists("b.m4a"))
    }

    func testSharedRecordingIsKeptAndBadNamesAreNeverFollowed() throws {
        let store = try SessionStore(path: ":memory:")
        try touch("shared.m4a")
        let a = try save(store, audio: "shared.m4a"), b = try save(store, audio: "shared.m4a")
        try SessionDeletion.delete(id: a, store: store, folder: dir)
        XCTAssertTrue(exists("shared.m4a"))               // b still points at it
        try SessionDeletion.delete(id: b, store: store, folder: dir)
        XCTAssertFalse(exists("shared.m4a"))
        let outside = dir.deletingLastPathComponent().appendingPathComponent("outside-\(UUID().uuidString).m4a")
        try Data("x".utf8).write(to: outside); defer { try? FileManager.default.removeItem(at: outside) }
        let c = try save(store, audio: "../" + outside.lastPathComponent)
        try SessionDeletion.delete(id: c, store: store, folder: dir)
        XCTAssertNil(try store.session(id: c))
        XCTAssertTrue(FileManager.default.fileExists(atPath: outside.path))   // a path that leaves the folder is not deleted
    }

    func testFailedRecordingRemovalKeepsTheRow() throws {
        let store = try SessionStore(path: ":memory:")
        try touch("a.m4a")
        let a = try save(store, audio: "a.m4a")
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: dir.path)   // the file cannot be unlinked
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path) }
        XCTAssertThrowsError(try SessionDeletion.delete(id: a, store: store, folder: dir))
        XCTAssertNotNil(try store.session(id: a))          // row and file stay together, so the user can retry
        XCTAssertTrue(exists("a.m4a"))
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path)
        XCTAssertTrue(try SessionDeletion.delete(id: a, store: store, folder: dir))
        XCTAssertFalse(exists("a.m4a"))
    }

    func testUnknownSessionDeletesNothing() throws {
        let store = try SessionStore(path: ":memory:")
        let a = try save(store, audio: nil)
        XCTAssertFalse(try SessionDeletion.delete(id: a + 99, store: store, folder: dir))
        XCTAssertNotNil(try store.session(id: a))
    }
}
