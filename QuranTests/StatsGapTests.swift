import XCTest
import SQLite3
@testable import Quran

/// Gaps left by the first stats tests (#53): the whole stats layer on a store migrated from a v1 history.sqlite, and the
/// calendar edge cases that move midnight (a zone whose DST starts at 00:00, the day a zone skipped, a 30-minute DST shift).
/// Temp folders and in-memory stores only.
final class StatsGapTests: XCTestCase {
    private var dir: URL!
    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("gap-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    // MARK: A v1 file opened by the current code

    /// What the first public build wrote: no audio_offset columns, user_version 1. Three sessions; session 2 has a marked-correct word.
    private func makeV1(at url: URL) throws {
        var raw: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path, &raw), SQLITE_OK)
        defer { sqlite3_close(raw) }
        XCTAssertEqual(sqlite3_exec(raw, """
        CREATE TABLE sessions (id INTEGER PRIMARY KEY AUTOINCREMENT, date REAL NOT NULL, first_flat INTEGER NOT NULL, last_flat INTEGER NOT NULL,
            first_page INTEGER NOT NULL, last_page INTEGER NOT NULL, accuracy REAL NOT NULL, duration REAL NOT NULL, audio_path TEXT);
        CREATE INDEX sessions_date ON sessions(date);
        CREATE TABLE word_results (session_id INTEGER NOT NULL REFERENCES sessions(id) ON DELETE CASCADE,
            flat INTEGER NOT NULL, outcome INTEGER NOT NULL, marked_correct INTEGER NOT NULL DEFAULT 0, PRIMARY KEY (session_id, flat));
        CREATE TABLE mistakes (id INTEGER PRIMARY KEY AUTOINCREMENT, session_id INTEGER NOT NULL REFERENCES sessions(id) ON DELETE CASCADE,
            flat INTEGER NOT NULL, expected TEXT NOT NULL, heard TEXT, type TEXT NOT NULL);
        CREATE INDEX mistakes_session ON mistakes(session_id);
        INSERT INTO sessions VALUES (1, 1000000, 10, 13, 1, 1, 0.5, 30, 'one.m4a'), (2, 2000000, 10, 13, 1, 2, 0.75, 40, 'two.m4a'), (3, 3000000, 10, 13, 1, 1, 1.0, 10, NULL);
        INSERT INTO word_results VALUES (1, 10, 0, 0), (1, 11, 1, 0), (1, 12, 1, 0), (1, 13, 0, 0),
                                        (2, 10, 0, 0), (2, 11, 1, 1), (2, 12, 0, 0), (2, 13, 0, 0),
                                        (3, 10, 0, 0), (3, 11, 0, 0), (3, 12, 0, 0), (3, 13, 0, 0);
        INSERT INTO mistakes VALUES (1, 1, 11, 'a', 'b', 'wrong'), (2, 1, 12, 'c', NULL, 'skipped'), (3, 2, 11, 'a', 'b', 'wrong');
        PRAGMA user_version = 1;
        """, nil, nil, nil), SQLITE_OK)
    }

    private func counts(_ url: URL) throws -> [Int] {
        var raw: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path, &raw), SQLITE_OK)
        defer { sqlite3_close(raw) }
        return try ["sessions", "word_results", "mistakes"].map { t in
            var st: OpaquePointer?
            XCTAssertEqual(sqlite3_prepare_v2(raw, "SELECT COUNT(*) FROM \(t)", -1, &st, nil), SQLITE_OK)
            defer { sqlite3_finalize(st) }
            XCTAssertEqual(sqlite3_step(st), SQLITE_ROW)
            return Int(sqlite3_column_int(st, 0))
        }
    }

    func testV1FileKeepsEveryRowThroughMigrationAndReopen() throws {
        let url = dir.appendingPathComponent("history.sqlite")
        try makeV1(at: url)
        XCTAssertEqual(try counts(url), [3, 12, 3])
        for _ in 0..<2 {   // second open is a no-op migration
            let store = try SessionStore(path: url.path)
            XCTAssertEqual(try store.version, SessionStore.schemaVersion)
            XCTAssertEqual(try store.sessions().count, 3)
        }
        XCTAssertEqual(try counts(url), [3, 12, 3])
        let store = try SessionStore(path: url.path)
        let two = try XCTUnwrap(store.session(id: 2))
        XCTAssertEqual(two.accuracy, 0.75); XCTAssertEqual(two.audioPath, "two.m4a")
        XCTAssertTrue(two.words.first { $0.flat == 11 }!.markedCorrect)         // the override written by the old build survives
        XCTAssertEqual(two.mistakes.map(\.flat), [11])                           // and its mistake row is still there
    }

    func testStatsLayerOnAMigratedHistory() throws {
        let url = dir.appendingPathComponent("history.sqlite")
        try makeV1(at: url)
        let store = try SessionStore(path: url.path)
        let rows = try store.statsRows()
        XCTAssertEqual(rows.map(\.id), [1, 2, 3])
        XCTAssertEqual(rows[0].openMistakes.sorted(), [11, 12])
        XCTAssertEqual(rows[1].openMistakes, [])                                 // marked correct: not counted
        XCTAssertEqual(HistoryStats.mostMissed(rows).map(\.flat), [11, 12])
        XCTAssertEqual(HistoryStats.mostMissed(rows).first?.count, 1)
        XCTAssertEqual(HistoryStats.juzCovered(rows, juzOfPage: { $0 <= 21 ? 1 : 2 }), [1])
        // A new mark on an old row moves the stored score by one word and still works without audio offsets.
        XCTAssertEqual(try store.setMarked(sessionID: 1, flat: 11, true), 0.75, accuracy: 1e-9)
        XCTAssertEqual(try store.setMarked(sessionID: 1, flat: 11, false), 0.5, accuracy: 1e-9)
        // Export carries the migrated rows, with no offset for the old words.
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: HistoryData.exportJSON(store: store)) as? [String: Any])
        let sessions = try XCTUnwrap(json["sessions"] as? [[String: Any]])
        XCTAssertEqual(sessions.count, 3)
        let words = sessions.flatMap { try? XCTUnwrap($0["words"] as? [[String: Any]]) }.flatMap { $0 }
        XCTAssertEqual(words.count, 12)
        XCTAssertTrue(words.allSatisfy { $0["audioOffset"] == nil || $0["audioOffset"] is NSNull }, "old words have no audio offset")
        XCTAssertEqual(sessions[1]["recording"] as? String, "two.m4a")
    }

    func testRetentionAndDeleteAllOnAMigratedHistory() throws {
        let url = dir.appendingPathComponent("history.sqlite")
        try makeV1(at: url)
        let rec = dir.appendingPathComponent("rec"); try FileManager.default.createDirectory(at: rec, withIntermediateDirectories: true)
        for n in ["one.m4a", "two.m4a", "keep.txt"] { try Data("a".utf8).write(to: rec.appendingPathComponent(n)) }
        let store = try SessionStore(path: url.path)
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "UTC")!
        // "now" is day 25 (2_160_000 s): sessions 1 (day 11) and 2 (day 23) are 14 and 2 days old.
        let now = Date(timeIntervalSince1970: 2_160_000)
        XCTAssertEqual(try HistoryData.deleteOlderThan(days: 7, now: now, calendar: cal, store: store, folder: rec), 1)
        XCTAssertEqual(try store.sessions().map(\.id).sorted(), [2, 3])
        XCTAssertFalse(FileManager.default.fileExists(atPath: rec.appendingPathComponent("one.m4a").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: rec.appendingPathComponent("two.m4a").path))
        try HistoryData.deleteAll(store: store, folder: rec)
        XCTAssertEqual(try counts(url), [0, 0, 0])                               // cascade took words and mistakes
        XCTAssertTrue(FileManager.default.fileExists(atPath: rec.appendingPathComponent("keep.txt").path))
    }

    func testEmptyFileWithNoTablesGetsTheSchema() throws {
        let url = dir.appendingPathComponent("history.sqlite")
        XCTAssertTrue(FileManager.default.createFile(atPath: url.path, contents: nil))   // version 0, nothing in it
        let store = try SessionStore(path: url.path)
        XCTAssertEqual(try store.version, SessionStore.schemaVersion)
        XCTAssertTrue(try store.sessions().isEmpty)
    }

    // MARK: Midnight moves

    /// A zone's rules come from the runner's tzdata, which may lack it or carry other history: skip rather than fail.
    private func cal(_ zone: String) throws -> Calendar {
        guard let tz = TimeZone(identifier: zone) else { throw XCTSkip("tzdata on this runner has no \(zone)") }
        var c = Calendar(identifier: .gregorian); c.timeZone = tz; c.firstWeekday = 2; return c
    }
    private func at(_ y: Int, _ m: Int, _ d: Int, _ h: Int, _ mi: Int = 0, _ c: Calendar) -> Date {
        c.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: mi))!
    }
    private func row(_ id: Int64, _ d: Date, _ acc: Double = 0.8) -> SessionStatsRow {
        SessionStatsRow(id: id, date: d, firstPage: 1, lastPage: 1, accuracy: acc, openMistakes: [])
    }

    /// São Paulo's DST used to start at 00:00 (2018-11-04): that day has no 00:xx, so its start of day is 01:00.
    func testStreakAndBucketsWhenMidnightDoesNotExist() throws {
        let c = try cal("America/Sao_Paulo")
        let start = c.startOfDay(for: at(2018, 11, 4, 12, 0, c))
        try XCTSkipUnless(c.component(.hour, from: start) == 1, "this tzdata has no midnight-start DST for Sao Paulo 2018")
        let dates = [at(2018, 11, 3, 23, 30, c), at(2018, 11, 4, 1, 15, c), at(2018, 11, 5, 0, 5, c)]
        XCTAssertTrue(HistoryStats.streaks(of: dates, now: at(2018, 11, 5, 12, 0, c), calendar: c) == (3, 3))
        let days = HistoryStats.accuracy(dates.enumerated().map { row(Int64($0.offset), $0.element) }, by: .day, calendar: c)
        XCTAssertEqual(days.map(\.sessions), [1, 1, 1])
        XCTAssertEqual(DashboardModel(rows: dates.enumerated().map { row(Int64($0.offset), $0.element) }, now: at(2018, 11, 5, 12, 0, c), calendar: c)
            .days.filter { $0.sessions > 0 }.count, 3)
    }

    /// Samoa skipped 2011-12-30 entirely: the 29th and the 31st are consecutive calendar days.
    func testStreakAcrossADayThatDidNotExist() throws {
        let c = try cal("Pacific/Apia")
        try XCTSkipUnless(c.dateComponents([.day], from: at(2011, 12, 29, 10, 0, c), to: at(2011, 12, 31, 10, 0, c)).day == 1, "this tzdata has no skipped day for Apia 2011")
        let dates = [at(2011, 12, 29, 10, 0, c), at(2011, 12, 31, 10, 0, c)]
        XCTAssertTrue(HistoryStats.streaks(of: dates, now: at(2011, 12, 31, 18, 0, c), calendar: c) == (2, 2))
    }

    /// Lord Howe shifts by 30 minutes; a late session on the long day stays on its own day.
    func testHalfHourDSTShiftKeepsDaysApart() throws {
        let c = try cal("Australia/Lord_Howe")
        try XCTSkipUnless(c.timeZone.daylightSavingTimeOffset(for: at(2026, 1, 15, 12, 0, c)) == 1800, "this tzdata has no 30-minute DST for Lord Howe")
        let dates = [at(2026, 4, 4, 23, 50, c), at(2026, 4, 5, 0, 10, c), at(2026, 4, 5, 23, 59, c), at(2026, 4, 6, 0, 1, c)]   // DST ends Apr 5
        XCTAssertTrue(HistoryStats.streaks(of: dates, now: at(2026, 4, 6, 9, 0, c), calendar: c) == (3, 3))
        XCTAssertEqual(HistoryStats.accuracy(dates.map { row(1, $0) }, by: .day, calendar: c).map(\.sessions), [1, 2, 1])
    }

    /// The 30-day windows are counted in calendar days, so a window crossing the 25-hour day still holds 30 days each.
    func testChangeWindowAcrossFallBack() throws {
        let c = try cal("America/New_York"), now = at(2026, 11, 20, 12, 0, c)
        let rows = [row(1, at(2026, 11, 1, 0, 30, c), 0.5),     // inside the last 30 days (starts Oct 22)
                    row(2, at(2026, 10, 21, 23, 30, c), 0.9),   // the prior period (Sep 22 - Oct 21)
                    row(3, at(2026, 10, 22, 0, 10, c), 0.7)]    // first minutes of the recent period
        let change = HistoryStats.change(rows, now: now, calendar: c)
        XCTAssertEqual(try XCTUnwrap(change), 0.6 - 0.9, accuracy: 1e-9)
    }
}
