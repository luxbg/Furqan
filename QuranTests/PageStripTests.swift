import Foundation
import SQLite3
import Testing
@testable import Quran

@MainActor
struct PageStripTests {
    private let index = PageIndex.shared

    /// Every surah banner, computed from the verse positions, against the page art's own `surah-name` lines.
    @Test func bannersMatchThePageArt() throws {
        var art: [[Int]] = []
        let store = QuranPageStore()
        let line = /data-line-number="(\d+)" data-type="surah-name"/
        for page in 1...PageIndex.pageCount {
            let svg = try String(contentsOf: try #require(store.svgURL(for: page)), encoding: .utf8)
            art += svg.matches(of: line).map { [page, Int($0.1)!] }
        }
        #expect(art == index.surahs.map { [$0.headerPage, $0.headerLine] })
    }

    /// Each Go to row lands on the page of the verse it names, read straight from the text database.
    @Test func rowsLandWhereTheyStart() throws {
        let store = QuranPageStore()
        _ = store
        var db: OpaquePointer?
        let url = try #require(Bundle.main.url(forResource: "quran", withExtension: "sqlite"))
        #expect(sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK)
        defer { sqlite3_close(db) }
        func page(_ sql: String) -> Int {
            var st: OpaquePointer?
            sqlite3_prepare_v2(db, sql, -1, &st, nil)
            defer { sqlite3_finalize(st) }
            return sqlite3_step(st) == SQLITE_ROW ? Int(sqlite3_column_int(st, 0)) : -1
        }
        for s in index.surahs { #expect(s.page == page("SELECT MIN(start_page) FROM ayahs WHERE surah = \(s.number)"), "surah \(s.number)") }
        for j in 1...30 { #expect(index.firstRub(juz: j).page == page("SELECT MIN(start_page) FROM ayahs WHERE juz_number = \(j)"), "juz \(j)") }
        for r in index.rubs { #expect(r.page == page("SELECT MIN(start_page) FROM ayahs WHERE rub_el_hizb_number = \(r.number)"), "rub \(r.number)") }
    }

    @Test func rubsAndPlaces() {
        #expect(index.rubs.map(\.number) == Array(1...240))
        // Page 502: Al-Ahqaf's banner opens ḥizb 51 (one mark, both); 505: a quarter in, at the top.
        let both = index.marks(page: 502)
        #expect(both.count == 1 && both[0].surah == 46 && both[0].line == 7 && both[0].rub?.hizb == 51 && both[0].rub?.quarter == 0)
        let quarter = index.marks(page: 505)
        #expect(quarter.count == 1 && quarter[0].surah == nil && quarter[0].line == 1 && quarter[0].rub?.quarter == 1)
        #expect(index.marks(page: 503).isEmpty)
        #expect(index.surah(onPage: 503).number == 46 && index.rub(onPage: 503).juz == 26)
        #expect(index.surah(onPage: 1).number == 1 && index.surah(onPage: 604).number == 114)
        #expect(index.firstRub(juz: 30).page == 582)
    }

    /// Without the direction isolates Foundation puts round what it inserts into a right-to-left sentence.
    private func plain(_ s: String) -> String { String(s.unicodeScalars.filter { !(0x2066...0x2069).contains($0.value) }.map(Character.init)) }

    @Test func words() {
        let en = PageStripText(language: .english, digits: .western), ar = PageStripText(language: .arabic, digits: .western)
        #expect(en.caption(page: 505, index: index) == ("Al-Ahqaf", "Juz 26 · ¼ Hizb 51"))
        #expect(plain(ar.caption(page: 505, index: index).rest) == "الجزء 26 · ربع الحزب 51")
        #expect(en.pageDigits(503) == "٥٠٣" && ar.pageDigits(503) == "٥٠٣")
        #expect(en.thumbnailLabel(page: 502, index: index) == "Page 502, Surah Al-Ahqaf starts, Hizb 51")
        #expect(plain(ar.thumbnailLabel(page: 503, index: index)) == "صفحة 503")
    }

    @Test func tapping() {
        typealias V = PageStripVisibility
        // At launch the bar is up alone: the first tap adds the strip, the next hides both, the next brings both.
        #expect(V.tap(barVisible: true, stripUp: false, allowed: true) == (false, true))
        #expect(V.tap(barVisible: true, stripUp: true, allowed: true) == (true, false))
        #expect(V.tap(barVisible: false, stripUp: false, allowed: true) == (true, true))
        // Reciting: the bar alone, as before.
        #expect(V.tap(barVisible: true, stripUp: false, allowed: false) == (true, false))
        #expect(V.tap(barVisible: false, stripUp: false, allowed: false) == (true, false))
    }

    @Test func typingAPageStopsAtTheLastOne() {
        #expect(GoToView.typing(6, after: "") == "6")
        #expect(GoToView.typing(0, after: "") == "")
        #expect(GoToView.typing(4, after: "60") == "604")
        #expect(GoToView.typing(5, after: "60") == "60")
    }

    @Test func marksStayAboveTheCurrentPagesNumber() {
        #expect(PageThumbnail.y(line: 15, current: true) < PageThumbnail.size.height - PageThumbnail.tabHeight)
        #expect(PageThumbnail.y(line: 1, current: false) < PageThumbnail.y(line: 15, current: false))
    }
}
