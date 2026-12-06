#if os(macOS)
import AppKit
#endif
import SwiftUI
import XCTest
@testable import Quran

/// The dashboard banner (#33, #34): streak cells, chart ranges, axis, text in both languages. Pure; fixed calendar and "now".
final class HistoryDashboardTests: XCTestCase {
    private var cal: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; c.firstWeekday = 2; return c }
    private var now: Date { cal.date(from: DateComponents(year: 2026, month: 3, day: 20, hour: 12))! }
    private func row(daysAgo: Int, acc: Double, hour: Int = 9, missed: [Int] = []) -> SessionStatsRow {
        let d = cal.date(bySettingHour: hour, minute: 0, second: 0, of: cal.date(byAdding: .day, value: -daysAgo, to: now)!)!
        return SessionStatsRow(id: Int64(daysAgo * 100 + hour), date: d, firstPage: 1, lastPage: 1, accuracy: acc, openMistakes: missed)
    }
    private func model(_ rows: [SessionStatsRow]) -> DashboardModel { DashboardModel(rows: rows, now: now, calendar: cal) }

    func testEmptyIsAllZero() {
        let m = model([])
        XCTAssertEqual([m.current, m.longest], [0, 0])
        XCTAssertFalse(m.hasSessions)
        XCTAssertEqual(m.days.count, 35)
        XCTAssertTrue(m.days.allSatisfy { $0.sessions == 0 })
        XCTAssertTrue(m.chart(.month).isEmpty)
        XCTAssertNil(m.chart(.month).average)
    }

    func testCalendarLevelsFollowSessionsPerDay() {
        let rows = [row(daysAgo: 0, acc: 0.9), row(daysAgo: 0, acc: 0.9, hour: 12), row(daysAgo: 0, acc: 0.9, hour: 15), row(daysAgo: 1, acc: 0.9), row(daysAgo: 2, acc: 0.9)]
            + (0..<5).map { row(daysAgo: 5, acc: 0.8, hour: 6 + $0) }
        let m = model(rows)
        XCTAssertEqual([m.current, m.longest], [3, 3])
        XCTAssertTrue(m.doneToday)
        XCTAssertEqual(m.days.count, 35)
        XCTAssertEqual(m.days.suffix(3).map(\.sessions), [1, 1, 3])   // 2 days ago, yesterday, today (3 sessions)
        XCTAssertEqual(m.days.suffix(3).map(\.level), [1, 1, 3])
        XCTAssertEqual(m.days[34 - 5].level, 4)
        XCTAssertEqual(m.days[0].level, 0)
        XCTAssertEqual(m.sessionDaysShown, 4)
        XCTAssertTrue(m.days.last!.isToday)
        XCTAssertEqual(m.days.filter(\.isToday).count, 1)
        XCTAssertEqual((0...6).map { DashboardModel.level(sessions: $0) }, [0, 1, 2, 3, 3, 4, 4])
    }

    func testStreakStillAliveBeforeTodaysSession() {
        let m = model([row(daysAgo: 1, acc: 0.9), row(daysAgo: 2, acc: 0.9)])
        XCTAssertEqual(m.current, 2)
        XCTAssertFalse(m.doneToday)
        XCTAssertEqual(m.days.suffix(3).map(\.sessions), [1, 1, 0])
    }

    func testBrokenStreakShowsLongestOnly() {
        let m = model([row(daysAgo: 10, acc: 0.9), row(daysAgo: 11, acc: 0.9), row(daysAgo: 12, acc: 0.9)])
        XCTAssertEqual([m.current, m.longest], [0, 3])
    }

    func testChartSpansFirstToLastSessionDay() {
        let c = model([row(daysAgo: 20, acc: 0.9), row(daysAgo: 3, acc: 0.8), row(daysAgo: 0, acc: 0.7)]).chart(.month)
        XCTAssertEqual(c.domain, 9...29)                       // no empty padding before the first or after the last session
        XCTAssertEqual(c.labelDays, [9, 19, 29])
        let one = model([row(daysAgo: 2, acc: 0.9)]).chart(.week)
        XCTAssertEqual(one.domain, 3...5)                      // a lone day gets a day either side
        XCTAssertEqual(one.labelDays, [4])
        let two = model([row(daysAgo: 3, acc: 0.9), row(daysAgo: 0, acc: 0.9)]).chart(.week)
        XCTAssertEqual(two.labelDays.count, 2)
        XCTAssertEqual(model([]).chart(.month).domain, 0...29)
    }

    func testChartWindowsAverageAndDots() {
        let rows = [row(daysAgo: 0, acc: 0.9), row(daysAgo: 0, acc: 0.8, hour: 18), row(daysAgo: 6, acc: 1), row(daysAgo: 7, acc: 0.5), row(daysAgo: 29, acc: 0.7)]
        let w = model(rows).chart(.week)
        XCTAssertEqual(w.dots.count, 3)                       // day 7 is outside the 7 days
        XCTAssertEqual(w.line.map(\.day), [0, 6])             // one point per day with sessions, oldest = 0
        XCTAssertEqual(w.line.last!.percent, 85, accuracy: 0.001)  // same-day sessions averaged
        XCTAssertEqual(w.average!, (90 + 80 + 100) / 3, accuracy: 0.001)
        let mo = model(rows).chart(.month)
        XCTAssertEqual(mo.dots.count, 5)
        XCTAssertEqual(mo.line.map(\.day), [0, 22, 23, 29])
        XCTAssertEqual(mo.days, 30)
    }

    func testHoverSnapsToNearestDayAndArrowsStep() {
        let c = model([row(daysAgo: 20, acc: 0.966), row(daysAgo: 10, acc: 0.8), row(daysAgo: 0, acc: 0.7)]).chart(.month)  // line days 9, 19, 29
        XCTAssertEqual(c.nearestIndex(toDay: 9), 0)
        XCTAssertEqual(c.nearestIndex(toDay: 13), 0)
        XCTAssertEqual(c.nearestIndex(toDay: 15), 1)
        XCTAssertEqual(c.nearestIndex(toDay: 14), 0)           // a tie takes the earlier point
        XCTAssertEqual(c.nearestIndex(toDay: 100), 2)
        XCTAssertEqual(c.nearestIndex(toDay: -5), 0)
        XCTAssertNil(model([]).chart(.month).nearestIndex(toDay: 3))
        XCTAssertEqual(c.step(from: nil, by: -1), 2)           // first key press lands on the newest
        XCTAssertEqual(c.step(from: 2, by: -1), 1)
        XCTAssertEqual(c.step(from: 0, by: -1), 0)             // stops at the ends
        XCTAssertEqual(c.step(from: 2, by: 1), 2)
        XCTAssertNil(model([]).chart(.month).step(from: nil, by: 1))
    }

    func testReadoutShowsDateAndExactPercent() {
        let c = model([row(daysAgo: 20, acc: 0.966)]).chart(.month)
        let en = HistoryText(language: .english, calendar: cal)
        XCTAssertEqual(en.exactPercent(c.line[0].percent), "96.6%")
        XCTAssertEqual(en.readout(c, c.line[0]), "Feb 28, 96.6%")
    }

    func testChangeVersusPriorPeriod() {
        XCTAssertEqual(model([row(daysAgo: 1, acc: 0.9), row(daysAgo: 20, acc: 0.8)]).chart(.week).change, nil)  // nothing in the 7 days before
        XCTAssertEqual(model([row(daysAgo: 1, acc: 0.9), row(daysAgo: 10, acc: 0.8)]).chart(.week).change, 10)
        XCTAssertEqual(model([row(daysAgo: 1, acc: 0.7), row(daysAgo: 10, acc: 0.8)]).chart(.week).change, -10)
    }

    func testAxisFollowsLowestScore() {
        XCTAssertEqual(model([row(daysAgo: 0, acc: 0.97)]).chart(.week).ticks, [80, 90, 100])
        XCTAssertEqual(model([row(daysAgo: 0, acc: 0.72)]).chart(.week).ticks, [70, 80, 90, 100])
        XCTAssertEqual(model([row(daysAgo: 0, acc: 0.64)]).chart(.week).ticks, [60, 70, 80, 90, 100])
        XCTAssertEqual(model([row(daysAgo: 0, acc: 0.3)]).chart(.week).ticks, [20, 40, 60, 80, 100])
        XCTAssertEqual(model([row(daysAgo: 0, acc: 0)]).chart(.week).ticks, [0, 20, 40, 60, 80, 100])
        XCTAssertEqual(model([]).chart(.week).ticks, [80, 90, 100])
    }

    func testTextEnglishAndArabic() {
        let en = HistoryText(language: .english, calendar: cal), ar = HistoryText(language: .arabic, calendar: cal)
        XCTAssertEqual(en.daysCount(1), "1 day")
        XCTAssertEqual(en.daysCount(6), "6 days")
        XCTAssertEqual(ar.daysCount(1), "يوم واحد")
        XCTAssertEqual(ar.daysCount(2), "يومان")
        XCTAssertEqual(ar.daysCount(6), "6 أيام")
        XCTAssertEqual(ar.daysCount(19), "19 يومًا")
        XCTAssertEqual(en.longest(19), "Longest: 19 days")
        XCTAssertEqual(en.points(4, range: .month), "+4 pts vs last month")
        XCTAssertEqual(en.points(-2, range: .week), "−2 pts vs last week")
        XCTAssertEqual(ar.points(4, range: .week).filter { $0 != "\u{2068}" && $0 != "\u{2069}" }, "+4 نقاط عن الأسبوع الماضي")  // minus the bidi isolates Foundation adds around %@
        XCTAssertEqual(en.today, "Today")
        XCTAssertEqual(ar.today, "اليوم")
        XCTAssertEqual(en.sessionsCount(0), "No sessions")
        XCTAssertEqual(en.sessionsCount(1), "1 session")
        XCTAssertEqual(ar.sessionsCount(2), "جلستان")
    }

    func testAccessibilityLabels() {
        let m = model([row(daysAgo: 0, acc: 0.9), row(daysAgo: 1, acc: 0.8)])
        let en = HistoryText(language: .english, calendar: cal), ar = HistoryText(language: .arabic, calendar: cal)
        XCTAssertEqual(en.streakLabel(m), "Streak: 2 days. Longest: 2 days")
        XCTAssertEqual(en.dayLabel(m.days.last!), "Today, Friday, March 20, 1 session")
        XCTAssertEqual(en.dayLabel(m.days[0]), "Saturday, February 14, No sessions")
        XCTAssertEqual(en.calendarLabel(m), "Last 5 weeks, 2 days with a session")
        XCTAssertEqual(en.chartLabel(m.chart(.week), range: .week), "Average accuracy 85% over the last 7 days.")
        XCTAssertEqual(en.chartLabel(model([]).chart(.month), range: .month), "Average accuracy. No sessions in the last 30 days")
        XCTAssertTrue(ar.streakLabel(m).contains("السلسلة المتواصلة: ") && ar.streakLabel(m).contains("يومان"))
        XCTAssertEqual(en.streakLabel(model([])), "No streak. Longest: 0 days")
    }

    func testJuzAccessibilityIdentifiesCompletedAndPartialJuz() {
        var juz = JuzProgress.empty
        juz[0] = JuzProgress(recited: 98, total: 100)
        juz[1] = JuzProgress(recited: 9799, total: 10000)
        juz[2] = JuzProgress(recited: 1, total: 2500)
        juz[3] = JuzProgress(recited: 1, total: 1000)
        juz[4] = JuzProgress(recited: 100, total: 100)
        let en = HistoryText(language: .english)
        let ar = HistoryText(language: .arabic, digits: .arabicIndic)
        XCTAssertEqual(en.juzRecited, "Juz recited")
        XCTAssertEqual(en.juzCount(juz), "2 of 30")
        let value = en.juzAccessibilityValue(juz)
        XCTAssertTrue(value.hasPrefix("Completed juz: 1 and 5."))
        XCTAssertTrue(value.contains("Juz 2, 97.9%"))
        XCTAssertTrue(value.contains("Juz 3, less than 0.1%"))
        XCTAssertTrue(value.contains("Juz 4, 0.1%"))
        XCTAssertFalse(value.contains("0.0%"))
        XCTAssertTrue(en.juzAccessibilityValue(JuzProgress.empty).isEmpty)
        XCTAssertTrue(ar.juzNumber(30).contains("٣٠"))
        XCTAssertTrue(ar.juzCount(juz).contains("٢"))
        let arabicValue = ar.juzAccessibilityValue(juz)
        XCTAssertTrue(arabicValue.hasPrefix("الأجزاء المكتملة:"))
        XCTAssertTrue(arabicValue.contains("٥"))
        XCTAssertTrue(arabicValue.contains("٩٧"))
        XCTAssertTrue(arabicValue.contains("أقل من"))
    }

    func testUnavailableJuzRetainsPreviousSuccessfulProgress() {
        let unavailable = model([])
        XCTAssertNil(unavailable.juz)

        var progress = JuzProgress.empty
        progress[0] = JuzProgress(recited: 1, total: 100)
        let loaded = DashboardModel(rows: [], now: now, calendar: cal, juz: progress)
        let failed = DashboardModel(rows: [], now: now, calendar: cal, juz: nil, previousJuz: loaded.juz)
        XCTAssertEqual(failed.juz, progress)

        let cleared = DashboardModel(rows: [], now: now, calendar: cal, juz: JuzProgress.empty, previousJuz: failed.juz)
        XCTAssertEqual(cleared.juz, JuzProgress.empty)
    }

    func testMostMissedCountsDistinctSessionsAcrossAllHistoryAndOpensLatest() {
        let oldest = row(daysAgo: 90, acc: 0.8, missed: [0, 1, 1])
        let latest = row(daysAgo: 1, acc: 0.9, missed: [0])
        let today = row(daysAgo: 0, acc: 1)
        let words = model([latest, today, oldest]).missedWords
        XCTAssertEqual(words.map(\.id), [0])
        XCTAssertEqual(words.map(\.count), [2])
        XCTAssertEqual(words.map(\.sessionID), [latest.id])
    }

    func testMostMissedKeepsFiveInRankOrder() {
        let all = Array(0..<6)
        let words = model([row(daysAgo: 0, acc: 0.9, missed: all), row(daysAgo: 1, acc: 0.8, missed: all),
                           row(daysAgo: 2, acc: 0.9, missed: [5])]).missedWords
        XCTAssertEqual(words.map(\.id), [5, 0, 1, 2, 3])
        XCTAssertEqual(words.map(\.count), [3, 2, 2, 2, 2])
        XCTAssertTrue(words.allSatisfy { !$0.refs.isEmpty && $0.glyphWidth > 0 })
    }

    @MainActor
    func testMostMissedSectionIsHiddenWithoutRepeatedMistakes() throws {
        func height(_ missed: [Int]) throws -> Int {
            let m = model([row(daysAgo: 0, acc: 0.9, missed: [0]), row(daysAgo: 1, acc: 0.8, missed: missed)])
            let renderer = ImageRenderer(content: HistoryDashboard(model: m).frame(width: 760))
            return try XCTUnwrap(renderer.cgImage).height
        }
        let withoutRepeats = try height([])
        XCTAssertEqual(try height([1]), withoutRepeats)
        XCTAssertGreaterThan(try height([0]), withoutRepeats)
    }

    func testSameVerseMissedWordLabelsIncludePosition() throws {
        let db = RecitationResources.database()
        let ayah = try XCTUnwrap(db.ayahs.firstIndex { $0.surah == 2 && $0.ayahNumber == 5 })
        let start = db.flatStart(ofAyahIndex: ayah)
        let missed = [start, start + 2]
        let words = model([row(daysAgo: 0, acc: 0.9, missed: missed),
                           row(daysAgo: 1, acc: 0.9, missed: missed)]).missedWords
        XCTAssertEqual(words.map(\.verse), [5, 5])
        XCTAssertEqual(words.map(\.count), [2, 2])

        let en = HistoryText(language: .english)
        let ar = HistoryText(language: .arabic, digits: .arabicIndic)
        let arWestern = HistoryText(language: .arabic, digits: .western)
        XCTAssertEqual(words.map { en.missedWordLabel($0, surah: "Surah", verse: "Verse 5") },
                       ["Surah, Verse 5, word 1, Times missed: 2", "Surah, Verse 5, word 3, Times missed: 2"])
        let plain = { (s: String) in s.filter { !"\u{2068}\u{2069}".unicodeScalars.contains($0.unicodeScalars.first!) } }  // bidi isolates
        XCTAssertEqual(words.map { plain(ar.missedWordLabel($0, surah: "السورة", verse: "الآية ٥")) },
                       ["السورة, الآية ٥, الكلمة ١, عدد مرات الخطأ: ٢", "السورة, الآية ٥, الكلمة ٣, عدد مرات الخطأ: ٢"])
        let third = try XCTUnwrap(words.last)
        XCTAssertTrue(plain(arWestern.missedWordLabel(third, surah: "السورة", verse: "الآية 5")).contains("الكلمة 3"))
    }

    func testMostMissedTextFollowsLanguageAndDigitStyle() {
        let en = HistoryText(language: .english)
        let ar = HistoryText(language: .arabic, digits: .arabicIndic)
        XCTAssertEqual(en.mostMissedTitle, "Words you miss most")
        XCTAssertEqual(ar.mostMissedTitle, "أكثر كلماتك خطأً")
        XCTAssertEqual(en.missedCount(2), "Times missed: 2")
        XCTAssertTrue(ar.missedCount(2).hasPrefix("عدد مرات الخطأ:"))
        XCTAssertTrue(ar.missedCount(2).contains("٢"))
    }

    /// Uses the review sheet PNG convention. ImageRenderer draws the dashboard without a window.
    #if os(macOS)
    @MainActor
    func testWriteDashboardReviewImages() throws {
        guard let dir = ProcessInfo.processInfo.environment["QURAN_SHOT_DIR"] else { return }
        var juz = JuzProgress.empty
        juz[0] = JuzProgress(recited: 98, total: 100)
        juz[1] = JuzProgress(recited: 45, total: 100)
        juz[29] = JuzProgress(recited: 70, total: 100)
        let m = DashboardModel(rows: [row(daysAgo: 0, acc: 0.96, missed: Array(0..<5)),
                                      row(daysAgo: 1, acc: 0.8, missed: Array(0..<5)),
                                      row(daysAgo: 2, acc: 0.9, missed: [3, 4]), row(daysAgo: 3, acc: 0.95, missed: [4])],
                               now: now, calendar: cal, juz: juz)
        XCTAssertEqual(m.missedWords.count, 5)
        for language in AppLanguage.allCases {
            for (scheme, name): (ColorScheme, String) in [(.light, "light"), (.dark, "dark")] {
                let view = HistoryDashboard(model: m)
                    .frame(width: 760).padding(20).background(Theme.background)
                    .environment(\.locale, language.locale)
                    .environment(\.layoutDirection, language.layoutDirection)
                    .environment(\.colorScheme, scheme)
                let renderer = ImageRenderer(content: view)
                renderer.scale = 2
                let appearance = try XCTUnwrap(NSAppearance(named: scheme == .dark ? .darkAqua : .aqua))
                var image: CGImage?
                appearance.performAsCurrentDrawingAppearance { image = renderer.cgImage }
                let bitmap = NSBitmapImageRep(cgImage: try XCTUnwrap(image))
                let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                try png.write(to: URL(fileURLWithPath: dir).appendingPathComponent("dashboard-\(language.rawValue)-\(name).png"))
            }
        }
    }
    #endif

    func testNoDurationAnywhere() {
        // The banner reads rows that carry no duration at all.
        XCTAssertFalse(Mirror(reflecting: row(daysAgo: 0, acc: 1)).children.contains { $0.label?.lowercased().contains("duration") == true })
    }
}
