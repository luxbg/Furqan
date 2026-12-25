import Foundation
import SQLite3

/// How a word was judged at the end of a session. `flat` indices are `QuranDatabase.flatWords` positions.
nonisolated enum WordOutcome: Int { case correct = 0, mistake = 1 }

nonisolated enum MistakeType: String { case wrong, skipped, revealed }

nonisolated struct WordResult: Equatable {
    var flat: Int
    var outcome: WordOutcome
    /// Red word the reader tapped to mark correct (#66). Not counted in accuracy; History shows "marked correct".
    var markedCorrect = false
    /// Seconds from the recording's start when the tracker committed this word (approximate, see docs/tracking-engine.md "Audio offsets"). nil = no recording or never timed.
    var audioOffset: Double?
}

nonisolated struct MistakeRecord: Equatable {
    var flat: Int
    var expected: String
    /// What the ASR heard; nil when nothing was said (skipped, revealed).
    var heard: String?
    var type: MistakeType
    /// Same clock as `WordResult.audioOffset`; for skipped words the time of the word that exposed the skip.
    var audioOffset: Double?
}

/// One word the recognizer committed, in order: what it heard and the reference word it settled or was a wrong try at (`flat`; -1 = neither, e.g. a repeat). Empty `heard` on a record = no transcript saved.
nonisolated struct HeardWord: Equatable {
    var flat: Int
    var text: String
    /// Seconds from the recording's start; nil = no recording.
    var audioOffset: Double?
}

nonisolated struct SessionRecord: Equatable {
    var id: Int64 = 0
    var date: Date
    /// Flat word range the session covered, inclusive.
    var firstFlat: Int
    var lastFlat: Int
    var firstPage: Int
    var lastPage: Int
    /// 0...1, counted words only (marked-correct words excluded from the mistakes).
    var accuracy: Double
    /// Stored for stats only; never shown in UI.
    var durationSeconds: Double
    /// Path of the recording from #18, if any.
    var audioPath: String?
    var words: [WordResult] = []
    var mistakes: [MistakeRecord] = []
    /// The full ASR transcript (schema 3); empty for sessions saved before it.
    var heard: [HeardWord] = []

    /// Accuracy from the words, with every marked-correct red word counted as right (#66): the tracker's clean / attempted, minus the overrides.
    /// nil when the record has no words (nothing to recompute from).
    var countedAccuracy: Double? {
        words.isEmpty ? nil : Double(words.filter { $0.outcome == .correct || $0.markedCorrect }.count) / Double(words.count)
    }
}

/// A History list row: the session (no words or mistakes) and how many of its words still end red.
nonisolated struct SessionListItem: Equatable {
    var record: SessionRecord
    /// Mistakes the reader has not marked correct (#66); the same count the score is built from.
    var mistakeCount: Int
    /// Red words the reader marked correct (#66), shown as "N marked correct".
    var markedCount = 0
}

/// What the stats layer reads of a session (#53): enough for streaks, averages and most-missed words.
nonisolated struct SessionStatsRow: Equatable {
    var id: Int64
    var date: Date
    var firstPage: Int
    var lastPage: Int
    /// 0...1, marked-correct words already counted as right.
    var accuracy: Double
    /// Flat indices of red words not marked correct.
    var openMistakes: [Int]
}

/// The last row already shown; the next page starts after it.
nonisolated struct SessionCursor: Equatable {
    var date: Date
    var id: Int64
}

nonisolated struct SessionStoreError: Error { let message: String }

/// SQLite persistence for finished sessions. One file (`history.sqlite`), schema versioned with `PRAGMA user_version`.
/// Not thread-safe: use from one actor/queue.
nonisolated final class SessionStore {
    static let schemaVersion = 3
    private var db: OpaquePointer?
    /// SQLite's absolute filename, or nil for an in-memory or temporary database.
    var filePath: String? {
        guard let filename = sqlite3_db_filename(db, "main"), filename.pointee != 0 else { return nil }
        return String(cString: filename)
    }

    /// `path` ":memory:" for tests; nil = `~/Library/Application Support/<bundle>/history.sqlite`.
    init(path: String? = nil) throws {
        let p = try path ?? Self.defaultPath()
        if p != ":memory:" { // owner-only before SQLite writes anything, so a failed open or migration cannot leave looser perms
            if !FileManager.default.fileExists(atPath: p),
               !FileManager.default.createFile(atPath: p, contents: nil, attributes: [.posixPermissions: 0o600]) {
                throw SessionStoreError(message: "create \(p)")
            }
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: p)
        }
        guard sqlite3_open(p, &db) == SQLITE_OK else { throw SessionStoreError(message: "open \(p)") }
        sqlite3_busy_timeout(db, 5000)
        try exec("PRAGMA foreign_keys = ON")
        try migrate()
    }

    private init(reading path: String) throws {
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
            throw SessionStoreError(message: "open \(path)")
        }
        sqlite3_busy_timeout(db, 5000)
    }

    deinit { sqlite3_close(db) }

    /// `base` replaces Application Support (tests).
    static func defaultPath(base: URL? = nil) throws -> String {
        let base = try base ?? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        let dir = base.appendingPathComponent(Bundle.main.bundleIdentifier ?? "Furqan", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path) // dir may predate this build
        return dir.appendingPathComponent("history.sqlite").path
    }

    var version: Int {
        get throws { try query("PRAGMA user_version", []) { Int(sqlite3_column_int($0, 0)) }.first ?? 0 }
    }

    // MARK: API

    /// Reads from a private connection on the calling executor. Both queries see the same committed snapshot.
    /// `recitedFlats` is nil when only that query failed: the rest of the dashboard still shows.
    static func dashboardData(reading path: String) throws -> (rows: [SessionStatsRow], recitedFlats: [Int]?) {
        let reader = try SessionStore(reading: path)
        try reader.exec("BEGIN")
        // Closing the read connection ends the transaction, including when the query throws.
        return (try reader.statsRows(), try? reader.recitedFlats())
    }

    /// Saves a finished session with its words and mistakes in one transaction. Returns the new id.
    @discardableResult
    func save(_ s: SessionRecord) throws -> Int64 {
        try Self.check(accuracy: s.accuracy)
        guard s.durationSeconds.isFinite, s.durationSeconds >= 0 else { throw SessionStoreError(message: "duration \(s.durationSeconds) must be finite and >= 0") }
        guard s.date.timeIntervalSince1970.isFinite else { throw SessionStoreError(message: "date is not finite") }
        guard 0 <= s.firstFlat, s.firstFlat <= s.lastFlat, 0 <= s.firstPage, s.firstPage <= s.lastPage else {
            throw SessionStoreError(message: "bad range: words \(s.firstFlat)...\(s.lastFlat), pages \(s.firstPage)...\(s.lastPage)")
        }
        let offsets = s.words.compactMap(\.audioOffset) + s.mistakes.compactMap(\.audioOffset) + s.heard.compactMap(\.audioOffset)
        guard offsets.allSatisfy({ $0.isFinite && $0 >= 0 }) else { throw SessionStoreError(message: "audio offset must be finite and >= 0") }
        guard offsets.isEmpty || s.audioPath != nil else { throw SessionStoreError(message: "audio offsets without a recording") }
        var s = s
        // Offsets are approximate (quantised ASR times): one past the end of the recording is clamped to it, not refused, so the session still saves.
        for i in s.words.indices { s.words[i].audioOffset = s.words[i].audioOffset.map { min($0, s.durationSeconds) } }
        for i in s.mistakes.indices { s.mistakes[i].audioOffset = s.mistakes[i].audioOffset.map { min($0, s.durationSeconds) } }
        for i in s.heard.indices { s.heard[i].audioOffset = s.heard[i].audioOffset.map { min($0, s.durationSeconds) } }
        let range = s.firstFlat...s.lastFlat
        if let bad = s.words.map(\.flat).first(where: { !range.contains($0) }) ?? s.mistakes.map(\.flat).first(where: { !range.contains($0) }) {
            throw SessionStoreError(message: "word \(bad) outside session range \(range)")
        }
        try exec("BEGIN")
        do {
            try run("INSERT INTO sessions (date, first_flat, last_flat, first_page, last_page, accuracy, duration, audio_path) VALUES (?,?,?,?,?,?,?,?)",
                    [.d(s.date.timeIntervalSince1970), .i(s.firstFlat), .i(s.lastFlat), .i(s.firstPage), .i(s.lastPage),
                     .d(s.accuracy), .d(s.durationSeconds), .t(s.audioPath)])
            let id = sqlite3_last_insert_rowid(db)
            for w in s.words {
                try run("INSERT INTO word_results (session_id, flat, outcome, marked_correct, audio_offset) VALUES (?,?,?,?,?)",
                        [.i64(id), .i(w.flat), .i(w.outcome.rawValue), .i(w.markedCorrect ? 1 : 0), .d(w.audioOffset)])
            }
            for m in s.mistakes {
                try run("INSERT INTO mistakes (session_id, flat, expected, heard, type, audio_offset) VALUES (?,?,?,?,?,?)",
                        [.i64(id), .i(m.flat), .t(m.expected), .t(m.heard), .t(m.type.rawValue), .d(m.audioOffset)])
            }
            for (n, h) in s.heard.enumerated() {
                try run("INSERT INTO heard_words (session_id, seq, flat, text, audio_offset) VALUES (?,?,?,?,?)",
                        [.i64(id), .i(n), .i(h.flat), .t(h.text), .d(h.audioOffset)])
            }
            try exec("COMMIT")
            return id
        } catch {
            try? exec("ROLLBACK")
            throw error
        }
    }

    /// Newest first. `words`, `mistakes` and `heard` are empty here (list view); use `session(id:)` for the detail.
    func sessions(limit: Int = -1) throws -> [SessionRecord] {
        try query("SELECT id, date, first_flat, last_flat, first_page, last_page, accuracy, duration, audio_path FROM sessions ORDER BY date DESC, id DESC LIMIT ?",
                  [.i(limit)], row)
    }

    /// One page of the History list, newest first, starting after `cursor` (nil = the newest). Page with the last item's
    /// `cursor`; fewer than `limit` rows back means the end. Offset-free, so a session saved meanwhile cannot shift a page.
    func sessionList(limit: Int, after cursor: SessionCursor? = nil) throws -> [SessionListItem] {
        let count = "(SELECT COUNT(DISTINCT m.flat) FROM mistakes m WHERE m.session_id = sessions.id AND NOT EXISTS (SELECT 1 FROM word_results w WHERE w.session_id = m.session_id AND w.flat = m.flat AND w.marked_correct = 1))"
        let marked = "(SELECT COUNT(*) FROM word_results w WHERE w.session_id = sessions.id AND w.outcome = 1 AND w.marked_correct = 1)"
        let sql = "SELECT id, date, first_flat, last_flat, first_page, last_page, accuracy, duration, audio_path, \(count), \(marked) FROM sessions"
            + (cursor == nil ? "" : " WHERE date < ? OR (date = ? AND id < ?)") + " ORDER BY date DESC, id DESC LIMIT ?"
        let when = cursor?.date.timeIntervalSince1970
        let args: [Arg] = (cursor.map { [.d(when!), .d(when!), .i64($0.id)] } ?? []) + [.i(limit)]
        return try query(sql, args) { SessionListItem(record: row($0), mistakeCount: Int(sqlite3_column_int($0, 9)), markedCount: Int(sqlite3_column_int($0, 10))) }
    }

    func session(id: Int64) throws -> SessionRecord? {
        guard var s = try query("SELECT id, date, first_flat, last_flat, first_page, last_page, accuracy, duration, audio_path FROM sessions WHERE id = ?", [.i64(id)], row).first else { return nil }
        s.words = try query("SELECT flat, outcome, marked_correct, audio_offset FROM word_results WHERE session_id = ? ORDER BY flat", [.i64(id)]) {
            WordResult(flat: Int(sqlite3_column_int($0, 0)), outcome: try enumValue(WordOutcome(rawValue: Int(sqlite3_column_int($0, 1))), "outcome"), markedCorrect: sqlite3_column_int($0, 2) != 0, audioOffset: double($0, 3))
        }
        s.mistakes = try query("SELECT flat, expected, heard, type, audio_offset FROM mistakes WHERE session_id = ? ORDER BY flat, id", [.i64(id)]) {
            MistakeRecord(flat: Int(sqlite3_column_int($0, 0)), expected: text($0, 1) ?? "", heard: text($0, 2), type: try enumValue(MistakeType(rawValue: text($0, 3) ?? ""), "mistake type"), audioOffset: double($0, 4))
        }
        s.heard = try query("SELECT flat, text, audio_offset FROM heard_words WHERE session_id = ? ORDER BY seq", [.i64(id)]) {
            HeardWord(flat: Int(sqlite3_column_int($0, 0)), text: text($0, 1) ?? "", audioOffset: double($0, 2))
        }
        return s
    }

    /// Flags a word's red mark as marked-correct (#66), or clears it (undo), and stores the new `accuracy`, which the caller recomputes.
    /// The mistakes rows are not touched. Only words that ended as mistakes (red) can be marked; anything else throws.
    func setMarkedCorrect(sessionID: Int64, flat: Int, _ marked: Bool, accuracy: Double) throws {
        try Self.check(accuracy: accuracy)
        try exec("BEGIN")
        do {
            try run("UPDATE word_results SET marked_correct = ? WHERE session_id = ? AND flat = ? AND outcome = 1", [.i(marked ? 1 : 0), .i64(sessionID), .i(flat)])
            guard sqlite3_changes(db) == 1 else { throw SessionStoreError(message: "no mistake word \(flat) in session \(sessionID)") }
            try run("UPDATE sessions SET accuracy = ? WHERE id = ?", [.d(accuracy), .i64(sessionID)])
            try exec("COMMIT")
        } catch {
            try? exec("ROLLBACK")
            throw error
        }
    }

    /// "I said it right" (#66) and its Undo: flags one red word and moves the stored score by that one word (1 / words), so any
    /// mark can be undone in any order, even after the screen was closed, and the engine's original score comes back when all are undone.
    /// The mistake row is never touched. Returns the new score; marking a word that is already in that state changes nothing.
    @discardableResult
    func setMarked(sessionID: Int64, flat: Int, _ marked: Bool) throws -> Double {
        guard let s = try session(id: sessionID), let w = s.words.first(where: { $0.flat == flat && $0.outcome == .mistake }) else {
            throw SessionStoreError(message: "no mistake word \(flat) in session \(sessionID)")
        }
        let step = w.markedCorrect == marked ? 0 : (marked ? 1.0 : -1.0) / Double(s.words.count)
        let accuracy = min(max(s.accuracy + step, 0), 1)
        try setMarkedCorrect(sessionID: sessionID, flat: flat, marked, accuracy: accuracy)
        return accuracy
    }

    /// One light row per session for the stats layer, oldest first: score (kept in step with marked-correct overrides by `setMarked`),
    /// pages, and the red words still counted (marked-correct ones left out). No words, no audio.
    func statsRows() throws -> [SessionStatsRow] {
        var rows = try query("SELECT id, date, first_page, last_page, accuracy FROM sessions ORDER BY date, id", []) {
            SessionStatsRow(id: sqlite3_column_int64($0, 0), date: Date(timeIntervalSince1970: sqlite3_column_double($0, 1)),
                            firstPage: Int(sqlite3_column_int($0, 2)), lastPage: Int(sqlite3_column_int($0, 3)), accuracy: sqlite3_column_double($0, 4), openMistakes: [])
        }
        var open: [Int64: [Int]] = [:]
        for (id, flat) in try query("""
            SELECT m.session_id, m.flat FROM mistakes m
            WHERE NOT EXISTS (SELECT 1 FROM word_results w WHERE w.session_id = m.session_id AND w.flat = m.flat AND w.marked_correct = 1)
            GROUP BY m.session_id, m.flat
            """, [], { (sqlite3_column_int64($0, 0), Int(sqlite3_column_int($0, 1))) }) { open[id, default: []].append(flat) }
        for i in rows.indices { rows[i].openMistakes = open[rows[i].id] ?? [] }
        return rows
    }

    /// Distinct flat indices across saved sessions. A skip or hint excludes only that session’s result.
    func recitedFlats() throws -> [Int] {
        try query("""
            SELECT DISTINCT flat FROM (
                SELECT session_id, flat FROM word_results WHERE outcome IN (?, ?)
                EXCEPT
                SELECT m.session_id, m.flat FROM mistakes m
                JOIN word_results w ON w.session_id = m.session_id AND w.flat = m.flat
                WHERE m.type IN (?, ?) AND w.marked_correct = 0
            )
            """, [.i(WordOutcome.correct.rawValue), .i(WordOutcome.mistake.rawValue),
                  .t(MistakeType.skipped.rawValue), .t(MistakeType.revealed.rawValue)]) {
            Int(sqlite3_column_int64($0, 0))
        }
    }

    /// Ids and recording names of sessions dated before `cutoff`.
    func sessionIDs(before cutoff: Date) throws -> [Int64] {
        try query("SELECT id FROM sessions WHERE date < ? ORDER BY date, id", [.d(cutoff.timeIntervalSince1970)]) { sqlite3_column_int64($0, 0) }
    }

    /// Mistakes, words and results go with it (foreign-key cascade). Caller deletes the audio file.
    func delete(id: Int64) throws { try run("DELETE FROM sessions WHERE id = ?", [.i64(id)]) }

    /// Clears the recording link after the file was deleted (retention), so nothing points at a missing file.
    func clearAudioPath(_ audioPath: String) throws { try run("UPDATE sessions SET audio_path = NULL WHERE audio_path = ?", [.t(audioPath)]) }

    /// Every recording name a session row points to.
    func audioPaths() throws -> Set<String> { Set(try query("SELECT audio_path FROM sessions WHERE audio_path IS NOT NULL", []) { text($0, 0) ?? "" }) }

    /// Recording names kept by every session except `id` (the one being deleted).
    func audioPaths(excluding id: Int64) throws -> Set<String> {
        Set(try query("SELECT audio_path FROM sessions WHERE audio_path IS NOT NULL AND id != ?", [.i64(id)]) { text($0, 0) ?? "" })
    }

    func deleteAll() throws { try run("DELETE FROM sessions", []) }

    private static func check(accuracy: Double) throws {
        guard (0.0...1.0).contains(accuracy) else { throw SessionStoreError(message: "accuracy \(accuracy) not in 0...1") }
    }

    // MARK: Schema

    private func migrate() throws {
        let v = try version
        guard v <= Self.schemaVersion else { throw SessionStoreError(message: "history.sqlite is version \(v), this build supports \(Self.schemaVersion)") }
        guard v < Self.schemaVersion else { return }
        try exec("BEGIN")
        do {
            if v < 1 { try exec("""
            CREATE TABLE sessions (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                date REAL NOT NULL, first_flat INTEGER NOT NULL, last_flat INTEGER NOT NULL,
                first_page INTEGER NOT NULL, last_page INTEGER NOT NULL,
                accuracy REAL NOT NULL, duration REAL NOT NULL, audio_path TEXT);
            CREATE INDEX sessions_date ON sessions(date);
            CREATE TABLE word_results (
                session_id INTEGER NOT NULL REFERENCES sessions(id) ON DELETE CASCADE,
                flat INTEGER NOT NULL, outcome INTEGER NOT NULL, marked_correct INTEGER NOT NULL DEFAULT 0,
                PRIMARY KEY (session_id, flat));
            CREATE TABLE mistakes (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                session_id INTEGER NOT NULL REFERENCES sessions(id) ON DELETE CASCADE,
                flat INTEGER NOT NULL, expected TEXT NOT NULL, heard TEXT, type TEXT NOT NULL);
            CREATE INDEX mistakes_session ON mistakes(session_id);
            """) }
            if v < 2 { try exec("""
            ALTER TABLE word_results ADD COLUMN audio_offset REAL;
            ALTER TABLE mistakes ADD COLUMN audio_offset REAL;
            """) }
            if v < 3 { try exec("""
            CREATE TABLE heard_words (
                session_id INTEGER NOT NULL REFERENCES sessions(id) ON DELETE CASCADE,
                seq INTEGER NOT NULL, flat INTEGER NOT NULL, text TEXT NOT NULL, audio_offset REAL,
                PRIMARY KEY (session_id, seq));
            """) }
            try exec("PRAGMA user_version = \(Self.schemaVersion)")
            try exec("COMMIT")
        } catch {
            try? exec("ROLLBACK")
            throw error
        }
    }

    // MARK: SQLite helpers

    private enum Arg { case i(Int), i64(Int64), d(Double?), t(String?) }

    private func exec(_ sql: String) throws {
        var err: UnsafeMutablePointer<CChar>?
        guard sqlite3_exec(db, sql, nil, nil, &err) == SQLITE_OK else {
            let m = err.map { String(cString: $0) } ?? "sqlite"
            sqlite3_free(err)
            throw SessionStoreError(message: m)
        }
    }

    private func prepare(_ sql: String, _ args: [Arg]) throws -> OpaquePointer {
        var st: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &st, nil) == SQLITE_OK, let st else {
            throw SessionStoreError(message: String(cString: sqlite3_errmsg(db)))
        }
        for (n, a) in args.enumerated() {
            let i = Int32(n + 1)
            switch a {
            case .i(let v): sqlite3_bind_int64(st, i, Int64(v))
            case .i64(let v): sqlite3_bind_int64(st, i, v)
            case .d(let v):
                if let v { sqlite3_bind_double(st, i, v) } else { sqlite3_bind_null(st, i) }
            case .t(let v):
                if let v { sqlite3_bind_text(st, i, v, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self)) } else { sqlite3_bind_null(st, i) }
            }
        }
        return st
    }

    private func run(_ sql: String, _ args: [Arg]) throws {
        let st = try prepare(sql, args)
        defer { sqlite3_finalize(st) }
        guard sqlite3_step(st) == SQLITE_DONE else { throw SessionStoreError(message: String(cString: sqlite3_errmsg(db))) }
    }

    private func query<T>(_ sql: String, _ args: [Arg], _ map: (OpaquePointer) throws -> T) throws -> [T] {
        let st = try prepare(sql, args)
        defer { sqlite3_finalize(st) }
        var out: [T] = []
        var rc = sqlite3_step(st)
        while rc == SQLITE_ROW { out.append(try map(st)); rc = sqlite3_step(st) }
        guard rc == SQLITE_DONE else { throw SessionStoreError(message: String(cString: sqlite3_errmsg(db))) }
        return out
    }

    private func enumValue<T>(_ v: T?, _ what: String) throws -> T {
        guard let v else { throw SessionStoreError(message: "unknown \(what) in history.sqlite") }
        return v
    }

    private func text(_ st: OpaquePointer, _ c: Int32) -> String? {
        sqlite3_column_text(st, c).map { String(cString: $0) }
    }

    private func double(_ st: OpaquePointer, _ c: Int32) -> Double? {
        sqlite3_column_type(st, c) == SQLITE_NULL ? nil : sqlite3_column_double(st, c)
    }

    private func row(_ st: OpaquePointer) -> SessionRecord {
        SessionRecord(id: sqlite3_column_int64(st, 0), date: Date(timeIntervalSince1970: sqlite3_column_double(st, 1)),
                      firstFlat: Int(sqlite3_column_int(st, 2)), lastFlat: Int(sqlite3_column_int(st, 3)),
                      firstPage: Int(sqlite3_column_int(st, 4)), lastPage: Int(sqlite3_column_int(st, 5)),
                      accuracy: sqlite3_column_double(st, 6), durationSeconds: sqlite3_column_double(st, 7), audioPath: text(st, 8))
    }
}
