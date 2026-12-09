import Foundation
import SQLite3

/// Where surahs and rubʿ al-ḥizb start in the mushaf (#205): page, and line on that page. Read once from `quran.sqlite`.
nonisolated struct PageIndex {
    static let pageCount = 604
    static let linesPerPage = 15

    struct Surah: Identifiable, Equatable {
        let number: Int
        /// The page of its first verse.
        let page: Int
        /// Where its name banner is drawn: a banner can close the page before the first verse.
        let headerPage: Int
        let headerLine: Int
        let verseCount: Int
        var id: Int { number }
    }

    struct Rub: Identifiable, Equatable {
        /// 1...240.
        let number: Int
        let page: Int
        let line: Int
        let surah: Int
        let ayah: Int
        let juz: Int
        var id: Int { number }
        var hizb: Int { (number + 3) / 4 }
        /// 0 = the ḥizb itself starts, 1...3 = that many quarters in.
        var quarter: Int { (number - 1) % 4 }
    }

    /// One thing drawn on a thumbnail: a surah's banner, a rubʿ start, or both on one line.
    struct Mark: Equatable {
        var line: Int
        var surah: Int?
        var rub: Rub?
    }

    let surahs: [Surah]
    let rubs: [Rub]
    private let marksByPage: [Int: [Mark]]

    static let shared = PageIndex()

    init(bundle: Bundle = .main) {
        var db: OpaquePointer?
        guard let url = bundle.url(forResource: "quran", withExtension: "sqlite"),
              sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { fatalError("could not open quran.sqlite") }
        defer { sqlite3_close(db) }
        func rows(_ sql: String) -> [[Int]] {
            var st: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &st, nil) == SQLITE_OK else { fatalError("could not prepare: \(sql)") }
            defer { sqlite3_finalize(st) }
            var out: [[Int]] = []
            while sqlite3_step(st) == SQLITE_ROW { out.append((0..<sqlite3_column_count(st)).map { Int(sqlite3_column_int(st, $0)) }) }
            return out
        }

        surahs = rows("""
            SELECT s.number, a.start_page, a.start_line, s.ayah_count
            FROM surahs s JOIN ayahs a ON a.surah = s.number AND a.ayah_number = 1 ORDER BY s.number
            """).map { r in
            // The banner sits above the first verse, with the basmala between them where the surah has one of its own
            // (all but Al-Fatihah, where it is verse 1, and At-Tawbah). `PageIndexTests` checks every banner against the page art.
            var page = r[1], line = r[2] - (r[0] == 1 || r[0] == 9 ? 1 : 2)
            if line < 1 { page -= 1; line += Self.linesPerPage }
            return Surah(number: r[0], page: r[1], headerPage: page, headerLine: line, verseCount: r[3])
        }
        rubs = rows("""
            SELECT rub_el_hizb_number, start_page, start_line, surah, ayah_number, juz_number FROM ayahs
            WHERE id IN (SELECT MIN(id) FROM ayahs GROUP BY rub_el_hizb_number) ORDER BY id
            """).map { Rub(number: $0[0], page: $0[1], line: $0[2], surah: $0[3], ayah: $0[4], juz: $0[5]) }

        var marks: [Int: [Mark]] = [:]
        for s in surahs { marks[s.headerPage, default: []].append(Mark(line: s.headerLine, surah: s.number)) }
        for rub in rubs {
            // A rubʿ that opens a surah is marked on that surah's banner line, when both are on one page.
            if rub.ayah == 1, let i = marks[rub.page]?.firstIndex(where: { $0.surah == rub.surah }) {
                marks[rub.page]?[i].rub = rub
            } else {
                marks[rub.page, default: []].append(Mark(line: rub.line, rub: rub))
            }
        }
        marksByPage = marks.mapValues { $0.sorted { $0.line < $1.line } }
    }

    func marks(page: Int) -> [Mark] { marksByPage[page] ?? [] }
    func surah(_ number: Int) -> Surah { surahs[number - 1] }
    /// The surah the page is named by: the last one that has begun by the end of the page.
    func surah(onPage page: Int) -> Surah { surahs.last { $0.page <= page } ?? surahs[0] }
    /// The last rubʿ that has begun by the end of the page.
    func rub(onPage page: Int) -> Rub { rubs.last { $0.page <= page } ?? rubs[0] }
    /// A juzʾ is eight rubʿ.
    func firstRub(juz: Int) -> Rub { rubs[(juz - 1) * 8] }
}
