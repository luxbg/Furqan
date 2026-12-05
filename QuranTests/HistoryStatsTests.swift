import XCTest
@testable import Quran

/// The stats layer (#53): streaks, accuracy buckets, juz, most-missed, retention, export, delete-all. Temp in-memory store and temp folders only.
final class HistoryStatsTests: XCTestCase {
    private func cal(_ zone: String = "UTC") -> Calendar {
        var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: zone)!; c.firstWeekday = 2; return c
    }
    private func date(_ s: String, _ c: Calendar) -> Date {
        let f = DateFormatter(); f.calendar = c; f.timeZone = c.timeZone; f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd HH:mm"
        return f.date(from: s)!
    }
    private func row(_ id: Int64 = 1, _ d: Date, acc: Double = 0.9, pages: ClosedRange<Int> = 1...1, missed: [Int] = []) -> SessionStatsRow {
        SessionStatsRow(id: id, date: d, firstPage: pages.lowerBound, lastPage: pages.upperBound, accuracy: acc, openMistakes: missed)
    }

    // MARK: Streaks

    func testStreaksEmptyAndOne() {
        let c = cal(), now = date("2026-03-10 12:00", c)
        XCTAssertTrue(HistoryStats.streaks(of: [], now: now, calendar: c) == (0, 0))
        XCTAssertTrue(HistoryStats.streaks(of: [date("2026-03-10 08:00", c)], now: now, calendar: c) == (1, 1))
    }

    func testStreakAliveThroughTodayThenBreaks() {
        let c = cal(), days = ["2026-03-07", "2026-03-08", "2026-03-09"].map { date($0 + " 20:00", c) }
        XCTAssertTrue(HistoryStats.streaks(of: days, now: date("2026-03-10 07:00", c), calendar: c) == (3, 3))   // none yet today: still alive
        XCTAssertTrue(HistoryStats.streaks(of: days, now: date("2026-03-11 07:00", c), calendar: c) == (0, 3))   // a day missed
    }

    func testGapsSameDayAndLongest() {
        let c = cal(), now = date("2026-03-20 10:00", c)
        let dates = ["2026-03-01 08:00", "2026-03-01 21:00", "2026-03-02 09:00", "2026-03-03 09:00", "2026-03-04 09:00",   // 4 days (two on the 1st)
                     "2026-03-10 09:00", "2026-03-19 09:00", "2026-03-20 09:00"].map { date($0, c) }
        XCTAssertTrue(HistoryStats.streaks(of: dates, now: now, calendar: c) == (2, 4))
    }

    func testStreakAcrossDSTAndTimeZones() {
        let ny = cal("America/New_York")
        // Spring forward (23 h day, Mar 8) and fall back (25 h day, Nov 1): still consecutive calendar days.
        let spring = ["2026-03-07 23:30", "2026-03-08 12:00", "2026-03-09 00:10"].map { date($0, ny) }
        XCTAssertTrue(HistoryStats.streaks(of: spring, now: date("2026-03-09 18:00", ny), calendar: ny) == (3, 3))
        let fall = ["2026-10-31 23:50", "2026-11-01 12:00", "2026-11-02 00:05"].map { date($0, ny) }
        XCTAssertTrue(HistoryStats.streaks(of: fall, now: date("2026-11-02 09:00", ny), calendar: ny) == (3, 3))
        // The same instants are different days in another zone: 23:30 New York on the 7th is already the 8th in UTC.
        let utc = cal("UTC"), late = [date("2026-03-07 23:30", ny)]
        XCTAssertEqual(utc.component(.day, from: late[0]), 8)
        XCTAssertTrue(HistoryStats.streaks(of: late + [date("2026-03-08 12:00", ny)], now: date("2026-03-08 13:00", ny), calendar: ny) == (2, 2))
        XCTAssertTrue(HistoryStats.streaks(of: late + [date("2026-03-08 12:00", ny)], now: date("2026-03-08 13:00", utc), calendar: utc) == (1, 1))
    }

    // MARK: Accuracy

    func testAccuracyBucketsByDayAndWeek() {
        let c = cal()
        let rows = [row(1, date("2026-03-02 09:00", c), acc: 0.6), row(2, date("2026-03-02 18:00", c), acc: 0.8),       // Mon
                    row(3, date("2026-03-04 09:00", c), acc: 1.0), row(4, date("2026-03-10 09:00", c), acc: 0.5)]       // Wed; next Tue
        let days = HistoryStats.accuracy(rows, by: .day, calendar: c)
        XCTAssertEqual(days.map(\.sessions), [2, 1, 1])
        XCTAssertEqual(days[0].average, 0.7, accuracy: 1e-9)
        let weeks = HistoryStats.accuracy(rows, by: .week, calendar: c)
        XCTAssertEqual(weeks.map(\.sessions), [3, 1])
        XCTAssertEqual(weeks[0].average, 0.8, accuracy: 1e-9)
        XCTAssertEqual(weeks[0].start, date("2026-03-02 00:00", c))
        XCTAssertTrue(HistoryStats.accuracy([], by: .day, calendar: c).isEmpty)
    }

    func testChangeVersusPreviousPeriod() {
        let c = cal(), now = date("2026-03-31 12:00", c)
        XCTAssertNil(HistoryStats.change([], now: now, calendar: c))
        let recent = row(1, date("2026-03-20 09:00", c), acc: 0.9), prior = row(2, date("2026-02-20 09:00", c), acc: 0.7)
        XCTAssertNil(HistoryStats.change([recent], now: now, calendar: c))             // nothing to compare with
        XCTAssertEqual(try XCTUnwrap(HistoryStats.change([recent, prior], now: now, calendar: c)), 0.2, accuracy: 1e-9)
        // the 30-day window includes today and excludes day 31
        let edge = row(3, date("2026-03-02 09:00", c), acc: 0.1), out = row(4, date("2026-03-01 09:00", c), acc: 0.5)
        XCTAssertEqual(try XCTUnwrap(HistoryStats.change([edge, out, prior], now: now, calendar: c)), 0.1 - 0.6, accuracy: 1e-9)
    }

    // MARK: Juz and missed

    func testJuzCountsAt98PercentWithoutRoundingUp() {
        let juzByFlat = Array(repeating: 1, count: 1000)
        let partial = JuzProgress.measure(recitedFlats: Array(0..<979), juzByFlat: juzByFlat)
        XCTAssertEqual(partial.count, 30)
        XCTAssertEqual(partial[0], JuzProgress(recited: 979, total: 1000))
        XCTAssertFalse(partial[0].isCounted)
        XCTAssertEqual(partial[0].fill, 0.979, accuracy: 0.0001)
        XCTAssertFalse(partial[1].isCounted)
        XCTAssertEqual(partial[1].fill, 0)

        let counted = JuzProgress.measure(recitedFlats: Array(0..<980), juzByFlat: juzByFlat)
        XCTAssertTrue(counted[0].isCounted)
        XCTAssertEqual(counted[0].fill, 1)
    }

    func testJuzMappingFollowsAyahsOnTheSamePage() throws {
        let db = RecitationResources.database()
        let before = try XCTUnwrap(db.ayahs.firstIndex { $0.id == 3092 })
        let after = try XCTUnwrap(db.ayahs.firstIndex { $0.id == 3093 })
        XCTAssertEqual(db.ayahs[before].startPage, db.ayahs[after].startPage)
        let byFlat = JuzTable.byFlat
        XCTAssertEqual(byFlat.count, db.flatWords.count)
        XCTAssertEqual(Set(byFlat), Set(1...30))
        XCTAssertEqual(byFlat[db.flatStart(ofAyahIndex: before)], 3)
        XCTAssertEqual(byFlat[db.flatStart(ofAyahIndex: after)], 4)
    }

    func testMostMissedCountsSessionsOnceAndSortsStably() {
        let d = Date()
        let rows = [row(1, d, missed: [7, 3, 7]), row(2, d, missed: [3, 9]), row(3, d, missed: [3])]
        let top = HistoryStats.mostMissed(rows)
        XCTAssertEqual(top.map(\.flat), [3, 7, 9]); XCTAssertEqual(top.map(\.count), [3, 1, 1])      // 7 repeated in one session counts once; ties by flat
        XCTAssertEqual(HistoryStats.mostMissed(rows, limit: 1).map(\.flat), [3])
        XCTAssertTrue(HistoryStats.mostMissed([], limit: 5).isEmpty)
    }

    // MARK: Store-backed

    private func save(_ store: SessionStore, _ d: Date, acc: Double = 0.8, audio: String? = nil, red: [Int] = [12, 15], pages: ClosedRange<Int> = 1...1) throws -> Int64 {
        let words = (10...19).map { WordResult(flat: $0, outcome: red.contains($0) ? .mistake : .correct) }
        return try store.save(SessionRecord(date: d, firstFlat: 10, lastFlat: 19, firstPage: pages.lowerBound, lastPage: pages.upperBound, accuracy: acc, durationSeconds: 7,
                                            audioPath: audio, words: words, mistakes: red.map { MistakeRecord(flat: $0, expected: "x", heard: nil, type: .skipped) }))
    }

    func testMarkedCorrectLeavesAccuracyAndMostMissed() throws {
        let store = try SessionStore(path: ":memory:"), d = Date()
        let a = try save(store, d), _ = try save(store, d)
        XCTAssertEqual(try store.statsRows().flatMap(\.openMistakes).sorted(), [12, 12, 15, 15])
        try store.setMarked(sessionID: a, flat: 12, true)
        let rows = try store.statsRows()
        XCTAssertEqual(rows[0].openMistakes, [15]); XCTAssertEqual(rows[0].accuracy, 0.9, accuracy: 1e-9)
        XCTAssertEqual(HistoryStats.mostMissed(rows).map { [$0.flat, $0.count] }, [[15, 2], [12, 1]])
        XCTAssertEqual(HistoryStats.accuracy(rows, by: .day, calendar: cal()).first?.average ?? 0, 0.85, accuracy: 1e-9)    // (0.9 + 0.8) / 2
    }

    func testSeparateStatsReaderSeesSavedMarksAndUndo() throws {
        XCTAssertThrowsError(try SessionStore.dashboardData(reading: dir.appendingPathComponent("missing.sqlite").path))
        let path = dir.appendingPathComponent("history.sqlite").path
        let store = try SessionStore(path: path)
        let readerPath = try XCTUnwrap(store.filePath)
        let id = try save(store, Date())
        let before = try SessionStore.dashboardData(reading: readerPath).rows
        XCTAssertEqual(before.map(\.id), [id])
        XCTAssertEqual(try SessionStore.dashboardData(reading: readerPath).recitedFlats?.sorted(), try store.recitedFlats().sorted())
        try store.setMarked(sessionID: id, flat: 12, true)
        let marked = try SessionStore.dashboardData(reading: readerPath).rows
        XCTAssertEqual(marked.first?.openMistakes, [15])
        XCTAssertEqual(marked.first?.accuracy ?? 0, 0.9, accuracy: 1e-9)
        try store.setMarked(sessionID: id, flat: 12, false)
        XCTAssertEqual(try SessionStore.dashboardData(reading: readerPath).rows, before)
        XCTAssertNil(try SessionStore(path: ":memory:").filePath)
    }

    private var dir: URL!
    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("stats-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }
    private func touch(_ n: String) throws { try Data("a".utf8).write(to: dir.appendingPathComponent(n)) }
    private func exists(_ n: String) -> Bool { FileManager.default.fileExists(atPath: dir.appendingPathComponent(n).path) }

    func testRetentionDeletesOldSessionsAndTheirRecordingsOnly() throws {
        let c = cal(), now = date("2026-06-30 12:00", c), store = try SessionStore(path: ":memory:")
        try touch("old.m4a"); try touch("new.m4a"); try touch("stranger.txt")
        let old = try save(store, date("2026-01-01 09:00", c), audio: "old.m4a"), edge = try save(store, date("2026-05-31 11:00", c)), new = try save(store, date("2026-06-20 09:00", c), audio: "new.m4a")
        XCTAssertEqual(try HistoryData.deleteOlderThan(days: 30, now: now, calendar: c, store: store, folder: dir), 2)   // Jan 1 and May 31 11:00 (< Jun 1 12:00)
        XCTAssertEqual(try store.sessions().map(\.id), [new])
        XCTAssertFalse(exists("old.m4a")); XCTAssertTrue(exists("new.m4a")); XCTAssertTrue(exists("stranger.txt"))
        _ = (old, edge)
        XCTAssertThrowsError(try HistoryData.deleteOlderThan(days: 0, now: now, calendar: c, store: store, folder: dir))
        XCTAssertEqual(try HistoryData.deleteOlderThan(days: 30, now: now, calendar: c, store: try SessionStore(path: ":memory:"), folder: nil), 0)   // empty history
    }

    func testDeleteAllRemovesRecordingsButNothingOutsideTheFolder() throws {
        let store = try SessionStore(path: ":memory:")
        try touch("a.m4a"); try touch("b.m4a"); try touch("stranger.txt")
        let outside = dir.deletingLastPathComponent().appendingPathComponent("outside-\(UUID().uuidString).m4a")
        try Data("x".utf8).write(to: outside); defer { try? FileManager.default.removeItem(at: outside) }
        _ = try save(store, Date(), audio: "a.m4a"); _ = try save(store, Date(), audio: "b.m4a"); _ = try save(store, Date(), audio: "../" + outside.lastPathComponent); _ = try save(store, Date())
        try HistoryData.deleteAll(store: store, folder: dir)
        XCTAssertTrue(try store.sessions().isEmpty)
        XCTAssertFalse(exists("a.m4a")); XCTAssertFalse(exists("b.m4a"))
        XCTAssertTrue(exists("stranger.txt")); XCTAssertTrue(FileManager.default.fileExists(atPath: outside.path))
        try HistoryData.deleteAll(store: store, folder: dir)                       // empty history is fine
    }

    func testExportJSONHasEverythingAndMarkedCorrect() throws {
        let store = try SessionStore(path: ":memory:")
        XCTAssertEqual(try JSONSerialization.jsonObject(with: HistoryData.exportJSON(store: store)) as? [String: AnyHashable] ?? [:], ["version": 1, "sessions": [AnyHashable]()])
        let id = try save(store, Date(timeIntervalSince1970: 1_800_000_000), audio: "a.m4a"); _ = try save(store, Date(timeIntervalSince1970: 1_700_000_000))
        try store.setMarked(sessionID: id, flat: 12, true)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: HistoryData.exportJSON(store: store)) as? [String: Any])
        let sessions = try XCTUnwrap(json["sessions"] as? [[String: Any]])
        XCTAssertEqual(sessions.count, 2)
        XCTAssertEqual(sessions[0]["date"] as? String, "2023-11-14T22:13:20Z")        // oldest first, ISO 8601
        let s = sessions[1], words = try XCTUnwrap(s["words"] as? [[String: Any]])
        XCTAssertEqual(s["recording"] as? String, "a.m4a"); XCTAssertEqual((s["mistakes"] as? [Any])?.count, 2)
        XCTAssertEqual(words.first { $0["flat"] as? Int == 12 }?["markedCorrect"] as? Bool, true)
        XCTAssertEqual(words.count, 10)
    }

    // MARK: History and data pane (#46, #47)

    func testExportIncludesSessionLength() throws {
        let store = try SessionStore(path: ":memory:")
        _ = try save(store, Date(), audio: nil)  // saved with durationSeconds 7
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: HistoryData.exportJSON(store: store)) as? [String: Any])
        let session = try XCTUnwrap((json["sessions"] as? [[String: Any]])?.first)
        XCTAssertEqual(session["durationSeconds"] as? Double, 7)
    }

    private func tempFolder() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("hd-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    func testStorageSummaryCountsRecordingsAndSessions() throws {
        let dir = try tempFolder(), store = try SessionStore(path: ":memory:")
        try Data(count: 1000).write(to: dir.appendingPathComponent("a.m4a")); try Data(count: 500).write(to: dir.appendingPathComponent("b.m4a"))
        try Data(count: 9999).write(to: dir.appendingPathComponent("stranger.txt"))  // not a session's recording: not counted
        let early = Date(timeIntervalSince1970: 1_700_000_000)
        _ = try save(store, Date(timeIntervalSince1970: 1_800_000_000), audio: "a.m4a"); _ = try save(store, early, audio: "b.m4a"); _ = try save(store, early.addingTimeInterval(5), audio: nil)
        let db = dir.appendingPathComponent("h.sqlite"); try Data(count: 70).write(to: db); try Data(count: 30).write(to: URL(fileURLWithPath: db.path + "-wal"))
        let s = try HistoryData.storage(store: store, folder: dir, databaseURL: db)
        XCTAssertEqual(s, HistoryData.Storage(recordingBytes: 1500, historyBytes: 100, recordingCount: 2, sessionCount: 3, since: early))
        XCTAssertEqual(s.totalBytes, 1600)
        XCTAssertEqual(try HistoryData.storage(store: try SessionStore(path: ":memory:"), folder: nil, databaseURL: nil), HistoryData.Storage())
    }

    func testDeleteAllRecordingsKeepsScores() throws {
        let dir = try tempFolder(), store = try SessionStore(path: ":memory:")
        try Data(count: 10).write(to: dir.appendingPathComponent("a.m4a")); try Data(count: 10).write(to: dir.appendingPathComponent("stranger.txt"))
        let id = try save(store, Date(), audio: "a.m4a")
        try HistoryData.deleteAllRecordings(store: store, folder: dir)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("a.m4a").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("stranger.txt").path), "only the sessions' own recordings")
        let kept = try XCTUnwrap(try store.session(id: id))
        XCTAssertNil(kept.audioPath); XCTAssertEqual(kept.words.count, 10, "the score and words stay")
    }

    func testHistoryRetentionAtLaunch() throws {
        let c = cal(), now = date("2026-03-10 12:00", c), store = try SessionStore(path: ":memory:")
        _ = try save(store, date("2025-01-01 10:00", c)); _ = try save(store, date("2026-03-01 10:00", c))
        XCTAssertEqual(try HistoryData.applyHistoryRetention(days: nil, now: now, calendar: c, store: store, folder: nil), 0, "forever deletes nothing")
        XCTAssertEqual(try store.sessions().count, 2)
        XCTAssertEqual(try HistoryData.applyHistoryRetention(days: 90, now: now, calendar: c, store: store, folder: nil), 1)
        XCTAssertEqual(try store.sessions().count, 1)
    }
}
