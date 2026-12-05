import Foundation
import SQLite3

/// Numbers for the dashboard (#33, #34) and the History and data pane (#46, #47), worked out from `SessionStatsRow`s alone. Pure: the
/// calendar and "now" are passed in, so day boundaries, time zones and DST are testable. Session duration is never used here.
nonisolated enum HistoryStats {
    // MARK: Streaks

    /// Consecutive calendar days with at least one session. `current` counts back from today, and stays alive through today until it ends
    /// (yesterday was the last session day). Days are the calendar's own, so a 23 or 25 hour DST day is still one day.
    static func streaks(of dates: [Date], now: Date, calendar: Calendar) -> (current: Int, longest: Int) {
        let days = Set(dates.map { calendar.startOfDay(for: $0) }).sorted()
        // Not `date(byAdding:)` alone: on a day whose midnight does not exist (São Paulo before 2019) it keeps the 01:00 time of day.
        func next(_ d: Date) -> Date? { calendar.date(byAdding: .day, value: 1, to: d).map { calendar.startOfDay(for: $0) } }
        var longest = 0, run = 0, previous: Date?
        for day in days {
            if let previous, next(previous) == day { run += 1 } else { run = 1 }
            longest = max(longest, run)
            previous = day
        }
        guard let last = days.last else { return (0, 0) }
        let today = calendar.startOfDay(for: now)
        guard last == today || next(last) == today else { return (0, longest) }
        return (run, longest)
    }

    // MARK: Accuracy over time

    enum Bucket { case day, week }
    struct Point: Equatable { var start: Date; var average: Double; var sessions: Int }

    /// Mean score per day or week (the calendar's week), oldest first. Empty buckets are left out.
    static func accuracy(_ rows: [SessionStatsRow], by bucket: Bucket, calendar: Calendar) -> [Point] {
        var groups: [Date: [Double]] = [:]
        for r in rows {
            let start = bucket == .day ? calendar.startOfDay(for: r.date) : calendar.dateInterval(of: .weekOfYear, for: r.date)?.start ?? calendar.startOfDay(for: r.date)
            groups[start, default: []].append(r.accuracy)
        }
        return groups.keys.sorted().map { Point(start: $0, average: groups[$0]!.reduce(0, +) / Double(groups[$0]!.count), sessions: groups[$0]!.count) }
    }

    /// Mean score of the last `days` days (ending now) minus the mean of the `days` before them; nil when either period has no session.
    static func change(_ rows: [SessionStatsRow], days: Int = 30, now: Date, calendar: Calendar) -> Double? {
        let today = calendar.startOfDay(for: now)
        guard let recentStart = calendar.date(byAdding: .day, value: -(days - 1), to: today), let priorStart = calendar.date(byAdding: .day, value: -days, to: recentStart),
              let end = calendar.date(byAdding: .day, value: 1, to: today) else { return nil }
        func mean(_ from: Date, _ to: Date) -> Double? {
            let v = rows.filter { $0.date >= from && $0.date < to }.map(\.accuracy)
            return v.isEmpty ? nil : v.reduce(0, +) / Double(v.count)
        }
        guard let recent = mean(recentStart, end), let prior = mean(priorStart, recentStart) else { return nil }
        return recent - prior
    }

    /// Red words by how many sessions they were red in (marked-correct ones are not in `openMistakes`), most first; ties in reading order.
    static func mostMissed(_ rows: [SessionStatsRow], limit: Int = 10) -> [(flat: Int, count: Int)] {
        var counts: [Int: Int] = [:]
        for r in rows { for f in Set(r.openMistakes) { counts[f, default: 0] += 1 } }
        return counts.sorted { ($1.value, $0.key) < ($0.value, $1.key) }.prefix(max(0, limit)).map { (flat: $0.key, count: $0.value) }
    }
}

/// One segment of the dashboard strip, before applying the counted-juz display rule.
nonisolated struct JuzProgress: Equatable {
    var recited = 0
    var total = 0

    var isCounted: Bool { total > 0 && recited * 100 >= total * 98 }
    var fill: Double { isCounted ? 1 : total > 0 ? Double(recited) / Double(total) : 0 }

    static let numbers = 1...30
    static let empty = Array(repeating: JuzProgress(), count: numbers.count)

    static func measure(recitedFlats: [Int], juzByFlat: [Int]) -> [JuzProgress] {
        var progress = empty
        for juz in juzByFlat where numbers.contains(juz) { progress[juz - 1].total += 1 }
        for flat in recitedFlats where juzByFlat.indices.contains(flat) {
            let juz = juzByFlat[flat]
            if numbers.contains(juz) { progress[juz - 1].recited += 1 }
        }
        return progress
    }
}

/// Parallel to the tracker’s flat words, using each word’s ayah in the bundled Quran database.
nonisolated enum JuzTable {
    static let byFlat = load()

    private static func load() -> [Int] {
        var db: OpaquePointer?, st: OpaquePointer?
        guard let url = Bundle.main.url(forResource: "quran", withExtension: "sqlite") else { return [] }
        let opened = sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READONLY, nil)
        defer { sqlite3_close(db) }
        guard opened == SQLITE_OK,
              sqlite3_prepare_v2(db, "SELECT id, juz_number FROM ayahs", -1, &st, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(st) }
        var juzByAyah: [Int: Int] = [:]
        while sqlite3_step(st) == SQLITE_ROW {
            juzByAyah[Int(sqlite3_column_int(st, 0))] = Int(sqlite3_column_int(st, 1))
        }
        let quran = RecitationResources.database()
        let juzByAyahIndex = quran.ayahs.map { juzByAyah[$0.id] ?? 0 }
        return quran.flatWords.map { juzByAyahIndex[$0.ayahIndex] }
    }
}

/// What the History and data pane does to stored history (#46, #47). Every file removed is named by its stored bare file name inside
/// `folder` (`RecordingStore.delete` refuses anything else); nothing outside the Recordings folder is touched.
nonisolated enum HistoryData {
    /// Deletes sessions older than `days` days (and their recordings). Returns how many. `days` must be > 0.
    @discardableResult
    static func deleteOlderThan(days: Int, now: Date, calendar: Calendar, store: SessionStore, folder: URL?) throws -> Int {
        guard days > 0 else { throw SessionStoreError(message: "days \(days) must be > 0") }
        guard let cutoff = calendar.date(byAdding: .day, value: -days, to: now) else { return 0 }
        var n = 0
        for id in try store.sessionIDs(before: cutoff) where try SessionDeletion.delete(id: id, store: store, folder: folder) { n += 1 }
        return n
    }

    /// Deletes every session and every recording they point to. Recordings that fail to delete are left for the orphan sweep.
    static func deleteAll(store: SessionStore, folder: URL?) throws {
        let names = try store.audioPaths()
        try store.deleteAll()
        guard let folder else { return }
        for name in names { try? RecordingStore.delete(name, in: folder) }
    }

    /// What History and data shows: how much room recordings and history take, and what is in them.
    struct Storage: Equatable {
        var recordingBytes: Int64 = 0, historyBytes: Int64 = 0
        var recordingCount = 0, sessionCount = 0
        var since: Date?
        var totalBytes: Int64 { recordingBytes + historyBytes }
    }

    /// `databaseURL` is the history file (its -wal and -shm are counted too); nil for an in-memory store.
    static func storage(store: SessionStore, folder: URL?, databaseURL: URL?) throws -> Storage {
        let fm = FileManager.default
        func size(_ url: URL) -> Int64 { ((try? fm.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.int64Value ?? 0 }
        var out = Storage()
        let sessions = try store.sessions()
        out.sessionCount = sessions.count
        out.since = sessions.map(\.date).min()
        let names = try store.audioPaths()
        out.recordingCount = names.count
        if let folder { out.recordingBytes = names.reduce(0) { $0 + size((try? RecordingStore.resolve($1, in: folder)) ?? folder.appendingPathComponent("-")) } }
        if let databaseURL { out.historyBytes = ["", "-wal", "-shm"].reduce(0) { $0 + size(URL(fileURLWithPath: databaseURL.path + $1)) } }
        return out
    }

    /// Deletes every recording file the sessions point to and forgets the files; scores, mistakes and progress stay.
    static func deleteAllRecordings(store: SessionStore, folder: URL?) throws {
        let names = try store.audioPaths()
        for name in names {
            if let folder { try RecordingStore.delete(name, in: folder) }
            try store.clearAudioPath(name)
        }
    }

    /// What `deleteOlderThan(days:)` would remove right now: sessions, and how many of them have a recording. Deletes nothing.
    static func countOlderThan(days: Int, now: Date = Date(), calendar: Calendar = .current, store: SessionStore) throws -> (sessions: Int, recordings: Int) {
        guard days > 0, let cutoff = calendar.date(byAdding: .day, value: -days, to: now) else { return (0, 0) }
        let ids = try store.sessionIDs(before: cutoff)
        return (ids.count, try ids.filter { try store.session(id: $0)?.audioPath != nil }.count)
    }

    /// Deletes sessions older than the history retention setting (nil = keep forever), at launch. Returns how many went.
    @discardableResult
    static func applyHistoryRetention(days: Int?, now: Date = Date(), calendar: Calendar = .current, store: SessionStore, folder: URL?) throws -> Int {
        guard let days else { return 0 }
        return try deleteOlderThan(days: days, now: now, calendar: calendar, store: store, folder: folder)
    }

    /// Every session with its words and mistakes as pretty-printed JSON (dates ISO 8601, keys sorted), for "Export". The file is the person's own data, so it
    /// includes each session's length (`durationSeconds`); the app never shows it.
    static func exportJSON(store: SessionStore) throws -> Data {
        struct Out: Encodable {
            struct Word: Encodable { var flat: Int; var outcome: String; var markedCorrect: Bool; var audioOffset: Double? }
            struct Mistake: Encodable { var flat: Int; var expected: String; var heard: String?; var type: String; var audioOffset: Double? }
            struct Session: Encodable {
                var date: Date; var firstFlat: Int; var lastFlat: Int; var firstPage: Int; var lastPage: Int; var accuracy: Double
                var durationSeconds: Double; var recording: String?; var words: [Word]; var mistakes: [Mistake]
            }
            var version = 1
            var sessions: [Session]
        }
        let sessions = try store.sessions().reversed().compactMap { try store.session(id: $0.id) }.map { s in
            Out.Session(date: s.date, firstFlat: s.firstFlat, lastFlat: s.lastFlat, firstPage: s.firstPage, lastPage: s.lastPage, accuracy: s.accuracy,
                        durationSeconds: s.durationSeconds, recording: s.audioPath,
                        words: s.words.map { .init(flat: $0.flat, outcome: $0.outcome == .mistake ? "mistake" : "correct", markedCorrect: $0.markedCorrect, audioOffset: $0.audioOffset) },
                        mistakes: s.mistakes.map { .init(flat: $0.flat, expected: $0.expected, heard: $0.heard, type: $0.type.rawValue, audioOffset: $0.audioOffset) })
        }
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        enc.dateEncodingStrategy = .iso8601
        return try enc.encode(Out(sessions: sessions))
    }
}
