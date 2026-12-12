import XCTest
import SQLite3
@testable import Quran

final class SessionStoreTests: XCTestCase {
    private func sample(date: Double = 1000) -> SessionRecord {
        SessionRecord(date: Date(timeIntervalSince1970: date), firstFlat: 10, lastFlat: 14, firstPage: 1, lastPage: 2,
                      accuracy: 0.8, durationSeconds: 42.5, audioPath: "a.m4a",
                      words: (10...14).map { WordResult(flat: $0, outcome: $0 == 12 ? .mistake : .correct) },
                      mistakes: [MistakeRecord(flat: 12, expected: "الْحَمْدُ", heard: "الحمد", type: .wrong),
                                 MistakeRecord(flat: 13, expected: "لِلَّهِ", heard: nil, type: .skipped)],
                      heard: [HeardWord(flat: 10, text: "بسم", audioOffset: 0.5), HeardWord(flat: 12, text: "الحمد", audioOffset: 1.5)])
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
        XCTAssertEqual(s.accuracy, 0.8)
    }

    func testRecitedFlatsAcrossSessionsAndMarks() throws {
        let store = try SessionStore(path: ":memory:")
        XCTAssertTrue(try store.recitedFlats().isEmpty)
        var first = sample()
        first.words = (10...14).map { WordResult(flat: $0, outcome: $0 == 10 ? .correct : .mistake) }
        first.mistakes = [
            MistakeRecord(flat: 11, expected: "a", heard: "b", type: .wrong),
            MistakeRecord(flat: 12, expected: "a", heard: nil, type: .skipped),
            MistakeRecord(flat: 13, expected: "a", heard: nil, type: .revealed),
        ]
        let id = try store.save(first)
        XCTAssertEqual(try store.recitedFlats().sorted(), [10, 11, 14])

        try store.setMarked(sessionID: id, flat: 12, true)
        try store.setMarked(sessionID: id, flat: 13, true)
        XCTAssertEqual(try store.recitedFlats().sorted(), [10, 11, 12, 13, 14])
        try store.setMarked(sessionID: id, flat: 12, false)
        try store.setMarked(sessionID: id, flat: 13, false)

        var second = sample(date: 2000)
        second.words = [WordResult(flat: 10, outcome: .correct), WordResult(flat: 12, outcome: .correct)]
        second.mistakes = []
        let secondID = try store.save(second)
        XCTAssertEqual(try store.recitedFlats().sorted(), [10, 11, 12, 14])
        try store.delete(id: secondID)
        XCTAssertEqual(try store.recitedFlats().sorted(), [10, 11, 14])
        try store.deleteAll()
        XCTAssertTrue(try store.recitedFlats().isEmpty)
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
        XCTAssertEqual(try store?.version, SessionStore.schemaVersion)
        try store?.save(sample())
        store = nil
        let reopened = try SessionStore(path: path)
        XCTAssertEqual(try reopened.version, SessionStore.schemaVersion)
        XCTAssertEqual(try reopened.sessions().count, 1)
    }

    func testAudioOffsetsRoundTripAndNilByDefault() throws {
        let store = try SessionStore(path: ":memory:")
        var r = sample()
        r.words[1].audioOffset = 1.5
        r.words[2].audioOffset = 2.25
        r.mistakes[0].audioOffset = 2.25
        let id = try store.save(r)
        let back = try XCTUnwrap(store.session(id: id))
        XCTAssertEqual(back.words.map(\.audioOffset), [nil, 1.5, 2.25, nil, nil])
        XCTAssertEqual(back.mistakes.map(\.audioOffset), [2.25, nil])
    }

    func testBadOffsetsRejected() throws {
        let store = try SessionStore(path: ":memory:")
        for bad in [-1.0, .nan, .infinity] {
            var r = sample(); r.words[0].audioOffset = bad
            XCTAssertThrowsError(try store.save(r))
        }
        var noAudio = sample(); noAudio.audioPath = nil; noAudio.words[0].audioOffset = 1
        XCTAssertThrowsError(try store.save(noAudio), "offsets need a recording")
        XCTAssertEqual(try store.sessions().count, 0)
    }

    /// A real v1 file (schema as shipped) opens, keeps its rows with nil offsets, and takes new ones.
    func testMigratesV1() throws {
        let path = tempPath()
        defer { try? FileManager.default.removeItem(atPath: path) }
        var raw: OpaquePointer?
        XCTAssertEqual(sqlite3_open(path, &raw), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(raw, """
        CREATE TABLE sessions (id INTEGER PRIMARY KEY AUTOINCREMENT, date REAL NOT NULL, first_flat INTEGER NOT NULL, last_flat INTEGER NOT NULL,
            first_page INTEGER NOT NULL, last_page INTEGER NOT NULL, accuracy REAL NOT NULL, duration REAL NOT NULL, audio_path TEXT);
        CREATE INDEX sessions_date ON sessions(date);
        CREATE TABLE word_results (session_id INTEGER NOT NULL REFERENCES sessions(id) ON DELETE CASCADE,
            flat INTEGER NOT NULL, outcome INTEGER NOT NULL, marked_correct INTEGER NOT NULL DEFAULT 0, PRIMARY KEY (session_id, flat));
        CREATE TABLE mistakes (id INTEGER PRIMARY KEY AUTOINCREMENT, session_id INTEGER NOT NULL REFERENCES sessions(id) ON DELETE CASCADE,
            flat INTEGER NOT NULL, expected TEXT NOT NULL, heard TEXT, type TEXT NOT NULL);
        CREATE INDEX mistakes_session ON mistakes(session_id);
        INSERT INTO sessions VALUES (1, 1000, 10, 11, 1, 1, 0.5, 5, 'old.m4a');
        INSERT INTO word_results VALUES (1, 10, 0, 0), (1, 11, 1, 0);
        INSERT INTO mistakes VALUES (1, 1, 11, 'x', 'y', 'wrong');
        PRAGMA user_version = 1;
        """, nil, nil, nil), SQLITE_OK)
        sqlite3_close(raw)
        let store = try SessionStore(path: path)
        XCTAssertEqual(try store.version, SessionStore.schemaVersion)
        let old = try XCTUnwrap(store.session(id: 1))
        XCTAssertEqual(old.words.map(\.outcome), [.correct, .mistake])
        XCTAssertEqual(old.words.map(\.audioOffset), [nil, nil])
        XCTAssertEqual(old.mistakes.map(\.audioOffset), [nil])
        XCTAssertTrue(old.heard.isEmpty)  // saved before the transcript existed
        var r = sample(); r.words[0].audioOffset = 3
        XCTAssertEqual(try store.session(id: store.save(r))?.words[0].audioOffset, 3)
    }

    func testMissingRowThrowsAndChangesNothing() throws {
        let store = try SessionStore(path: ":memory:")
        let id = try store.save(sample())
        XCTAssertThrowsError(try store.setMarkedCorrect(sessionID: id, flat: 999, true, accuracy: 1))
        XCTAssertThrowsError(try store.setMarkedCorrect(sessionID: id, flat: 10, true, accuracy: 1)) // a correct word cannot be marked
        XCTAssertThrowsError(try store.setMarkedCorrect(sessionID: id + 1, flat: 12, true, accuracy: 1))
        XCTAssertEqual(try store.session(id: id)?.accuracy, 0.8)
    }

    func testNewerVersionRefused() throws {
        let path = NSTemporaryDirectory() + "store-\(UUID().uuidString).sqlite"
        defer { try? FileManager.default.removeItem(atPath: path) }
        var raw: OpaquePointer?
        XCTAssertEqual(sqlite3_open(path, &raw), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(raw, "PRAGMA user_version = 99", nil, nil, nil), SQLITE_OK)
        sqlite3_close(raw)
        XCTAssertThrowsError(try SessionStore(path: path))
    }

    func testFailedMigrationLeavesNothingBehind() throws {
        let path = NSTemporaryDirectory() + "store-\(UUID().uuidString).sqlite"
        defer { try? FileManager.default.removeItem(atPath: path) }
        var raw: OpaquePointer?
        XCTAssertEqual(sqlite3_open(path, &raw), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(raw, "CREATE TABLE mistakes (x)", nil, nil, nil), SQLITE_OK) // collides with the v1 schema, after sessions is created
        sqlite3_close(raw)
        XCTAssertThrowsError(try SessionStore(path: path))
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int, 0o600)
        XCTAssertEqual(sqlite3_open(path, &raw), SQLITE_OK)
        defer { sqlite3_close(raw) }
        var st: OpaquePointer?
        XCTAssertEqual(sqlite3_prepare_v2(raw, "SELECT count(*) FROM sqlite_master WHERE name = 'sessions'", -1, &st, nil), SQLITE_OK)
        XCTAssertEqual(sqlite3_step(st), SQLITE_ROW)
        XCTAssertEqual(sqlite3_column_int(st, 0), 0)
        sqlite3_finalize(st)
    }

    private func tempPath() -> String { NSTemporaryDirectory() + "store-\(UUID().uuidString).sqlite" }

    func testUnknownStoredValueThrows() throws {
        let path = tempPath()
        defer { try? FileManager.default.removeItem(atPath: path) }
        let store = try SessionStore(path: path)
        let id = try store.save(sample())
        var raw: OpaquePointer?
        XCTAssertEqual(sqlite3_open(path, &raw), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(raw, "UPDATE mistakes SET type = 'bogus'", nil, nil, nil), SQLITE_OK)
        sqlite3_close(raw)
        XCTAssertThrowsError(try store.session(id: id))
    }

    func testNotADatabaseThrows() throws {
        let path = tempPath()
        defer { try? FileManager.default.removeItem(atPath: path) }
        try Data(repeating: 0x41, count: 4096).write(to: URL(fileURLWithPath: path))
        XCTAssertThrowsError(try SessionStore(path: path))
    }

    func testStepErrorThrows() throws {
        let path = tempPath()
        defer { try? FileManager.default.removeItem(atPath: path) }
        let store = try SessionStore(path: path)
        let id = try store.save(sample())
        // a view that prepares fine but raises integer overflow when a row is evaluated
        var raw: OpaquePointer?
        XCTAssertEqual(sqlite3_open(path, &raw), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(raw, "DROP TABLE mistakes; CREATE VIEW mistakes AS SELECT abs(-9223372036854775807 - 1) AS id, 1 AS session_id, 1 AS flat, 'x' AS expected, NULL AS heard, 'wrong' AS type", nil, nil, nil), SQLITE_OK)
        sqlite3_close(raw)
        XCTAssertThrowsError(try store.session(id: id))
    }

    func testFileIsOwnerOnly() throws {
        let path = tempPath()
        defer { try? FileManager.default.removeItem(atPath: path) }
        _ = try SessionStore(path: path)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int, 0o600)
    }

    func testExistingLooseFileIsTightened() throws {
        let path = tempPath()
        defer { try? FileManager.default.removeItem(atPath: path) }
        XCTAssertTrue(FileManager.default.createFile(atPath: path, contents: nil, attributes: [.posixPermissions: 0o644]))
        _ = try SessionStore(path: path)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int, 0o600)
    }

    func testCreateFailureThrows() {
        XCTAssertThrowsError(try SessionStore(path: NSTemporaryDirectory() + "no-such-dir-\(UUID().uuidString)/h.sqlite"))
    }

    func testInvalidInputRejected() throws {
        let store = try SessionStore(path: ":memory:")
        for bad in [-0.1, 1.1, .nan] {
            var s = sample(); s.accuracy = bad
            XCTAssertThrowsError(try store.save(s))
        }
        var s = sample(); s.firstFlat = 15
        XCTAssertThrowsError(try store.save(s))
        s = sample(); s.firstFlat = -1
        XCTAssertThrowsError(try store.save(s))
        s = sample(); s.firstPage = 3
        XCTAssertThrowsError(try store.save(s))
        s = sample(); s.firstPage = -1
        XCTAssertThrowsError(try store.save(s))
        for flat in [9, 15] { // sample() covers 10...14
            s = sample(); s.words[0].flat = flat
            XCTAssertThrowsError(try store.save(s))
            s = sample(); s.mistakes[0].flat = flat
            XCTAssertThrowsError(try store.save(s))
        }
        for bad in [-1, .nan, .infinity] {
            s = sample(); s.durationSeconds = bad
            XCTAssertThrowsError(try store.save(s))
        }
        for bad in [Double.nan, .infinity, -.infinity] {
            s = sample(); s.date = Date(timeIntervalSince1970: bad)
            XCTAssertThrowsError(try store.save(s))
        }
        XCTAssertTrue(try store.sessions().isEmpty)
        let id = try store.save(sample())
        XCTAssertThrowsError(try store.setMarkedCorrect(sessionID: id, flat: 12, true, accuracy: 2))
        XCTAssertEqual(try store.session(id: id)?.accuracy, 0.8)
    }

    func testDefaultPath() throws {
        let base = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: base) }
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let path = try SessionStore.defaultPath(base: base)
        XCTAssertEqual(URL(fileURLWithPath: path).lastPathComponent, "history.sqlite")
        let dir = (path as NSString).deletingLastPathComponent
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: dir)[.posixPermissions] as? Int, 0o700)
    }

    func testListCountsRedWordsNotMarkedCorrect() throws {
        let store = try SessionStore(path: ":memory:")
        let id = try store.save(sample())  // mistakes on 12 and 13
        XCTAssertEqual(try store.sessionList(limit: 10).map(\.mistakeCount), [2])
        try store.setMarkedCorrect(sessionID: id, flat: 12, true, accuracy: 0.9)
        XCTAssertEqual(try store.sessionList(limit: 10).first?.mistakeCount, 1)
        var clean = sample(date: 5); clean.mistakes = []; clean.words = []
        try store.save(clean)
        XCTAssertEqual(try store.sessionList(limit: 10).map(\.mistakeCount), [1, 0])  // clean one is older
    }

    func testListPagesWithCursorAcrossEqualDates() throws {
        let store = try SessionStore(path: ":memory:")
        var ids: [Int64] = []
        for d in [1.0, 2, 2, 2, 3] { ids.append(try store.save(sample(date: d))) }
        var seen: [Int64] = [], cursor: SessionCursor?
        while true {
            let page = try store.sessionList(limit: 2, after: cursor)
            seen += page.map(\.record.id)
            guard page.count == 2, let last = page.last?.record else { break }
            cursor = SessionCursor(date: last.date, id: last.id)
        }
        XCTAssertEqual(seen, [ids[4], ids[3], ids[2], ids[1], ids[0]])
        XCTAssertEqual(try store.sessionList(limit: 10, after: SessionCursor(date: Date(timeIntervalSince1970: 1), id: ids[0])).count, 0)
        XCTAssertTrue(try store.sessionList(limit: 3).allSatisfy { $0.record.words.isEmpty && $0.record.mistakes.isEmpty })
    }
}
