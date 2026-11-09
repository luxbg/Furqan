import XCTest
@testable import Quran

@MainActor
final class HistorySessionListTests: XCTestCase {
    private var cal: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }
    private var now: Date { cal.date(from: DateComponents(year: 2026, month: 11, day: 9, hour: 12))! }
    private func date(_ daysAgo: Int, hour: Int = 9) -> Date { cal.date(byAdding: .day, value: -daysAgo, to: cal.date(bySettingHour: hour, minute: 5, second: 0, of: now)!)! }
    private func row(_ daysAgo: Int = 0, s1: Int = 67, a1: Int = 1, s2: Int = 67, a2: Int = 12, acc: Double = 0.94, mistakes: Int = 1, audio: String? = "a.m4a", pages: ClosedRange<Int> = 562...562) -> HistoryRow {
        let rec = SessionRecord(id: Int64(daysAgo + 1), date: date(daysAgo), firstFlat: 0, lastFlat: 1, firstPage: pages.lowerBound, lastPage: pages.upperBound, accuracy: acc, durationSeconds: 5, audioPath: audio)
        var r = HistoryRow(SessionListItem(record: rec, mistakeCount: mistakes)) { $0 == 0 ? VersePosition(surah: s1, ayah: a1) : VersePosition(surah: s2, ayah: a2) }
        r.record.id = Int64(daysAgo + 1)
        return r
    }
    /// Arabic strings wrap each inserted number in bidi isolates; they are invisible, so tests compare without them.
    private func plain(_ s: String) -> String { s.filter { !"\u{2066}\u{2067}\u{2068}\u{2069}".contains($0) } }
    private func text(_ l: AppLanguage, _ d: DigitStyle = .western) -> HistoryText { HistoryText(language: l, digits: d, calendar: cal) }

    func testGroupsByCalendarDayKeepingOrder() {
        let days = HistoryDays.group([row(0), row(0), row(1), row(5)], calendar: cal)
        XCTAssertEqual(days.map(\.rows.count), [2, 1, 1])
        XCTAssertEqual(HistoryDays.daysAgo(days[2].start, now: now, calendar: cal), 5)
    }

    func testDayTitlesEnglish() {
        let t = text(.english)
        XCTAssertEqual(t.dayTitle(date(0), now: now).title, "Today")
        XCTAssertEqual(t.dayTitle(date(0), now: now).detail, "November 9")
        XCTAssertEqual(t.dayTitle(date(1), now: now).title, "Yesterday")
        XCTAssertEqual(t.dayTitle(date(4), now: now).title, "Thursday")
        XCTAssertEqual(t.dayTitle(date(12), now: now).title, "October 28")
        XCTAssertNil(t.dayTitle(date(12), now: now).detail)
        XCTAssertEqual(t.dayTitle(date(400), now: now).title, "October 5, 2025")
    }

    func testDayTitlesArabic() {
        let t = text(.arabic)
        XCTAssertEqual(t.dayTitle(date(0), now: now).title, "اليوم")
        XCTAssertEqual(t.dayTitle(date(1), now: now).title, "أمس")
    }

    func testSurahNamesLoad() {
        XCTAssertEqual(SurahNames.all.count, 114)
        XCTAssertEqual(SurahNames.all[67]?.arabic, "الملك")
        XCTAssertEqual(SurahNames.all[67]?.translation, "The Sovereignty")
    }

    func testRowTextEnglish() {
        let t = text(.english), r = row()
        XCTAssertEqual(t.name(r), "الملك")
        XCTAssertEqual(t.translation(r), "Al-Mulk · The Sovereignty")
        XCTAssertEqual(t.verses(r), "Verses 1–12")
        XCTAssertEqual(t.verses(row(a2: 1)), "Verse 1")
        XCTAssertEqual(t.verses(row(s1: 1, a1: 1, s2: 2, a2: 5)), "1:1 – 2:5")
        XCTAssertEqual(t.name(row(s1: 1, a1: 1, s2: 2, a2: 5)), "الفاتحة – البقرة")
        XCTAssertEqual(t.pages(r), "Page 562")
        XCTAssertEqual(t.pages(row(pages: 562...563)), "Pages 562–563")
        XCTAssertEqual([0, 1, 4].map(t.mistakes), ["No mistakes", "1 mistake", "4 mistakes"])
    }

    func testArabicShowsArabicNameOnlyAndFollowsDigitStyle() {
        let r = row(pages: 562...563)
        XCTAssertNil(text(.arabic).translation(r))
        XCTAssertEqual(plain(text(.arabic, .arabicIndic).verses(r)), "الآيات ١–١٢")
        XCTAssertEqual(plain(text(.arabic, .western).verses(r)), "الآيات 1–12")
        XCTAssertEqual(plain(text(.arabic, .western).pages(r)), "الصفحات ٥٦٢–٥٦٣")  // page numbers stay Arabic-Indic
        XCTAssertEqual([0, 1, 2, 3, 11].map { plain(text(.arabic).mistakes($0)) }, ["لا أخطاء", "خطأ واحد", "خطآن", "3 أخطاء", "11 خطأً"])
    }

    func testVoiceOverLabel() {
        let l = text(.english).label(row(1, mistakes: 3, audio: nil), now: now)
        XCTAssertTrue(l.hasPrefix("الملك, Al-Mulk · The Sovereignty, Verses 1–12. Page 562. Score 94 percent. 3 mistakes."), l)
        XCTAssertTrue(l.hasSuffix("Yesterday. No recording"), l)
        XCTAssertFalse(text(.english).label(row(audio: "a.m4a"), now: now).contains("No recording"))
        let saving = HistoryRow(PendingSession(date: now, firstFlat: 0, lastFlat: 1)) { _ in VersePosition(surah: 67, ayah: 1) }
        XCTAssertTrue(text(.english).label(saving, now: now).hasSuffix("Saving, not available yet"))
        XCTAssertEqual(saving.id, HistoryRow.savingID)
        XCTAssertFalse(saving.hasRecording)
    }

    func testModelPagesToTheEnd() throws {
        let store = try SessionStore(path: ":memory:")
        for d in 1...5 { try store.save(SessionRecord(date: Date(timeIntervalSince1970: Double(d)), firstFlat: 1, lastFlat: 2, firstPage: 1, lastPage: 1, accuracy: 1, durationSeconds: 1)) }
        let model = HistoryListModel(store: store, pageSize: 2)
        model.reload()
        XCTAssertEqual(model.items.count, 2); XCTAssertFalse(model.reachedEnd)
        model.loadMore(); model.loadMore()
        XCTAssertEqual(model.items.map(\.record.date.timeIntervalSince1970), [5, 4, 3, 2, 1]); XCTAssertTrue(model.reachedEnd)
        model.loadMore()
        XCTAssertEqual(model.items.count, 5)
        model.reload()
        XCTAssertEqual(model.items.count, 2)
    }
}
