import XCTest
@testable import Quran

final class SessionStoreTests: XCTestCase {
    private func sample(date: Double = 1000) -> SessionRecord {
        SessionRecord(date: Date(timeIntervalSince1970: date), firstFlat: 10, lastFlat: 14, firstPage: 1, lastPage: 2,
                      accuracy: 0.8, durationSeconds: 42.5, audioPath: "a.m4a",
                      words: (10...14).map { WordResult(flat: $0, outcome: $0 == 12 ? .mistake : .correct) },
                      mistakes: [MistakeRecord(flat: 12, expected: "الْحَمْدُ", heard: "الحمد", type: .wrong),
                                 MistakeRecord(flat: 13, expected: "لِلَّهِ", heard: nil, type: .skipped)])
    }

    func testRoundTrip() throws {
        let store = try SessionStore(path: ":memory:")
        let id = try store.save(sample())
        var expected = sample(); expected.id = id
        XCTAssertEqual(try store.session(id: id), expected)
        XCTAssertNil(try store.session(id: id + 1))
    }

    func testListNewestFirstWithoutDetail() throws {
        let store = try SessionStore(path: ":memory:")
        try store.save(sample(date: 1)); let b = try store.save(sample(date: 3)); try store.save(sample(date: 2))
        let list = try store.sessions()
        XCTAssertEqual(list.map(\.date.timeIntervalSince1970), [3, 2, 1])
        XCTAssertEqual(list[0].id, b)
        XCTAssertTrue(list[0].words.isEmpty && list[0].mistakes.isEmpty)
        XCTAssertEqual(try store.sessions(limit: 2).count, 2)
    }

    func testMarkedCorrectAndUndo() throws {
        let store = try SessionStore(path: ":memory:")
        let id = try store.save(sample())
        try store.setMarkedCorrect(sessionID: id, flat: 12, true, accuracy: 1)
        var s = try XCTUnwrap(store.session(id: id))
        XCTAssertTrue(s.words.first { $0.flat == 12 }!.markedCorrect)
        XCTAssertEqual(s.accuracy, 1)
        try store.setMarkedCorrect(sessionID: id, flat: 12, false, accuracy: 0.8)
        s = try XCTUnwrap(store.session(id: id))
        XCTAssertFalse(s.words.first { $0.flat == 12 }!.markedCorrect)
    }

    func testDeleteCascades() throws {
        let store = try SessionStore(path: ":memory:")
        let id = try store.save(sample()); let keep = try store.save(sample(date: 5))
        try store.delete(id: id)
        XCTAssertNil(try store.session(id: id))
        XCTAssertEqual(try store.session(id: keep)?.mistakes.count, 2)
        try store.deleteAll()
        XCTAssertTrue(try store.sessions().isEmpty)
    }

    func testSaveIsAtomic() throws {
        let store = try SessionStore(path: ":memory:")
        var s = sample(); s.words.append(s.words[0]) // duplicate primary key
        XCTAssertThrowsError(try store.save(s))
        XCTAssertTrue(try store.sessions().isEmpty)
    }

    func testPersistsAndMigrationVersion() throws {
        let path = NSTemporaryDirectory() + "store-\(UUID().uuidString).sqlite"
        defer { try? FileManager.default.removeItem(atPath: path) }
        var store: SessionStore? = try SessionStore(path: path)
        XCTAssertEqual(store?.version, SessionStore.schemaVersion)
        try store?.save(sample())
        store = nil
        let reopened = try SessionStore(path: path)
        XCTAssertEqual(reopened.version, SessionStore.schemaVersion)
        XCTAssertEqual(try reopened.sessions().count, 1)
    }
}
