import XCTest
@testable import Quran

/// "I said it right" (#66): the override on the mistake row, the recomputed score, and every number that reads it. Temp in-memory store only.
final class SessionMarkCorrectTests: XCTestCase {
    private func save(_ store: SessionStore) throws -> Int64 {
        // 10 words: 8 right, 2 red (flat 12 and 15)
        let words = (10...19).map { WordResult(flat: $0, outcome: $0 == 12 || $0 == 15 ? .mistake : .correct) }
        let mistakes = [12, 15].map { MistakeRecord(flat: $0, expected: "x", heard: "y", type: .wrong) }
        return try store.save(SessionRecord(date: Date(), firstFlat: 10, lastFlat: 19, firstPage: 1, lastPage: 1, accuracy: 0.8, durationSeconds: 9,
                                            audioPath: nil, words: words, mistakes: mistakes))
    }

    func testMarkRecomputesAccuracyAndUndoRestoresIt() throws {
        let store = try SessionStore(path: ":memory:")
        let id = try save(store)
        XCTAssertEqual(try store.setMarked(sessionID: id, flat: 12, true), 0.9, accuracy: 1e-9)
        var s = try XCTUnwrap(store.session(id: id))
        XCTAssertEqual(s.accuracy, 0.9, accuracy: 1e-9)
        XCTAssertEqual(s.mistakes.map(\.flat), [12, 15])                       // the original rows are never deleted
        XCTAssertTrue(s.words.first { $0.flat == 12 }!.markedCorrect)
        XCTAssertEqual(try store.setMarked(sessionID: id, flat: 15, true), 1.0, accuracy: 1e-9)
        XCTAssertEqual(try store.setMarked(sessionID: id, flat: 12, false), 0.9, accuracy: 1e-9)
        XCTAssertEqual(try store.setMarked(sessionID: id, flat: 15, false), 0.8, accuracy: 1e-9)
        s = try XCTUnwrap(store.session(id: id))
        XCTAssertEqual(s.accuracy, 0.8, accuracy: 1e-9)
        XCTAssertFalse(s.words.contains { $0.markedCorrect })
    }

    func testUndoInAnyOrderAndAfterReopenKeepsTheStoredScore() throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("mark-\(UUID().uuidString).sqlite").path
        defer { try? FileManager.default.removeItem(atPath: path) }
        var store: SessionStore? = try SessionStore(path: path)
        let id = try save(store!)
        try store!.setMarkedCorrect(sessionID: id, flat: 12, false, accuracy: 0.75)   // a stored score the words alone would not give
        XCTAssertEqual(try store!.setMarked(sessionID: id, flat: 12, true), 0.85, accuracy: 1e-9)   // mark A
        XCTAssertEqual(try store!.setMarked(sessionID: id, flat: 15, true), 0.95, accuracy: 1e-9)    // mark B
        XCTAssertEqual(try store!.setMarked(sessionID: id, flat: 12, false), 0.85, accuracy: 1e-9)  // undo A: B stays counted
        store = nil
        store = try SessionStore(path: path)                                                         // reopened
        XCTAssertEqual(try store!.setMarked(sessionID: id, flat: 15, false), 0.75, accuracy: 1e-9)  // undo B: the stored score is back
        XCTAssertEqual(try store!.setMarked(sessionID: id, flat: 15, false), 0.75, accuracy: 1e-9)  // repeating changes nothing
    }

    func testOnlyRedWordsOfThatSessionCanBeMarked() throws {
        let store = try SessionStore(path: ":memory:")
        let id = try save(store)
        XCTAssertThrowsError(try store.setMarked(sessionID: id, flat: 11, true))      // a right word
        XCTAssertThrowsError(try store.setMarked(sessionID: id, flat: 99, true))
        XCTAssertThrowsError(try store.setMarked(sessionID: id + 1, flat: 12, true))
        XCTAssertEqual(try XCTUnwrap(store.session(id: id)).accuracy, 0.8, accuracy: 1e-9)
    }

    func testHistoryListCountsMistakesAndMarked() throws {
        let store = try SessionStore(path: ":memory:")
        let id = try save(store)
        var item = try XCTUnwrap(store.sessionList(limit: 10).first)
        XCTAssertEqual(item.mistakeCount, 2); XCTAssertEqual(item.markedCount, 0)
        try store.setMarked(sessionID: id, flat: 12, true)
        item = try XCTUnwrap(store.sessionList(limit: 10).first)
        XCTAssertEqual(item.mistakeCount, 1); XCTAssertEqual(item.markedCount, 1)
        XCTAssertEqual(item.record.accuracy, 0.9, accuracy: 1e-9)
    }

    func testDetailAndHistoryTextFollowTheOverride() throws {
        let store = try SessionStore(path: ":memory:")
        let id = try save(store)
        try store.setMarked(sessionID: id, flat: 12, true)
        let d = SessionDetail(record: try XCTUnwrap(store.session(id: id)), database: QuranDatabase())
        XCTAssertEqual(d.open, 1); XCTAssertEqual(d.markedCorrect, 1); XCTAssertEqual(d.percent, 90)
        let en = HistoryText(language: .english, digits: .western), ar = HistoryText(language: .arabic, digits: .western)
        XCTAssertEqual(en.marked(1), "1 marked correct")
        XCTAssertNil(en.marked(0))
        XCTAssertNotEqual(ar.marked(1), en.marked(1))
        for k: String.LocalizationValue in ["Undo", "I said it right"] { XCTAssertNotEqual(SessionDetailText(language: .english).s(k), SessionDetailText(language: .arabic).s(k)) }
    }
}

/// The dock's mistake jumps follow the overrides (#66): the plan is rebuilt from the record, and the player uses the new one.
@MainActor
final class PlaybackOverrideTests: XCTestCase {
    final class Clip: ClipPlaying {
        var currentTime = 0.0, duration = 60.0, rate: Float = 1
        func play() -> Bool { true }
        func pause() {}
        func stop() {}
    }

    func testMarkedWordIsSkippedByNextAndRestoredByUndo() throws {
        let db = QuranDatabase()
        let store = try SessionStore(path: ":memory:")
        let flats = [12, 15]
        let words = (10...19).map { WordResult(flat: $0, outcome: flats.contains($0) ? .mistake : .correct, audioOffset: Double($0)) }
        let id = try store.save(SessionRecord(date: Date(), firstFlat: 10, lastFlat: 19, firstPage: 1, lastPage: 1, accuracy: 0.8, durationSeconds: 20, audioPath: "a.m4a", words: words,
                                              mistakes: flats.map { MistakeRecord(flat: $0, expected: "x", heard: nil, type: .skipped, audioOffset: Double($0)) }))
        let player = SessionPlayer(plan: PlaybackPlan(record: try XCTUnwrap(store.session(id: id)), database: db), clip: Clip())
        XCTAssertEqual(player.plan.ticks.map(\.flat), [12, 15])
        try store.setMarked(sessionID: id, flat: 12, true)
        player.plan = PlaybackPlan(record: try XCTUnwrap(store.session(id: id)), database: db)
        XCTAssertEqual(player.plan.ticks.map(\.flat), [15])
        player.next()
        XCTAssertEqual(player.position, 11 - PlaybackPlan.lead, accuracy: 0.001)       // 15's lead-in (11, 13, 14; 12 skipped), not the cleared 12's
        try store.setMarked(sessionID: id, flat: 12, false)
        player.plan = PlaybackPlan(record: try XCTUnwrap(store.session(id: id)), database: db)
        XCTAssertEqual(player.plan.ticks.map(\.flat), [12, 15])
        player.close()
    }
}
