import SwiftUI
import Charts

// MARK: Model

/// What the History dashboard shows: streak, recent accuracy, juz recited, and repeated mistakes.
/// The calendar and "now" are passed in. Session duration is never shown.
nonisolated struct DashboardModel {
    enum Range: Int, CaseIterable { case week = 7, month = 30 }
    struct MissedWord: Identifiable {
        let id: Int  // flat word index
        let count: Int
        let sessionID: Int64
        let surah: SurahInfo
        let verse: Int
        let position: Int
        let refs: [GlyphRef]
        let glyphWidth: CGFloat
        static let glyphHeight = 32.0
    }
    /// One calendar cell: how many sessions that day, and the colour step (0 none ... 4 most) it is drawn with.
    struct Day { var date: Date; var sessions: Int; var isToday: Bool; var level: Int { DashboardModel.level(sessions: sessions) } }

    /// `day` counts from the oldest day of the range (0) to today (`days - 1`); `percent` is 0...100.
    struct Chart {
        struct Point { var day: Int; var percent: Double }
        var start: Date
        var days: Int
        var line: [Point]
        var dots: [Point]
        var average: Double?
        /// Whole points against the period before; nil when either period has no session.
        var change: Int?
        var ticks: [Int]
        /// Days (`day` values) the x axis spans: first to last day with a session, so the line runs edge to edge. One lone day gets a day either side.
        var domain: ClosedRange<Int>
        /// Days to label under the plot, oldest first: both ends and, when there is room, the days between.
        var labelDays: [Int]
        var isEmpty: Bool { dots.isEmpty }

        /// Index in `line` of the point on the day nearest `day` (the earlier one on a tie); nil without points. Hover snaps with this.
        func nearestIndex(toDay day: Int) -> Int? {
            line.indices.min { abs(line[$0].day - day) < abs(line[$1].day - day) }
        }

        /// Arrow-key step through `line`: the newest point first when nothing is picked yet, then one point at a time, stopping at the ends.
        func step(from index: Int?, by delta: Int) -> Int? {
            guard !line.isEmpty else { return nil }
            guard let index else { return line.count - 1 }
            return min(max(index + delta, 0), line.count - 1)
        }

        func date(of point: Point, calendar: Calendar = .current) -> Date { calendar.date(byAdding: .day, value: point.day, to: start) ?? start }
    }

    static let calendarDays = 35

    /// GitHub-style steps: 1, 2, 3-4, 5+ sessions in a day.
    static func level(sessions n: Int) -> Int { n <= 0 ? 0 : n == 1 ? 1 : n == 2 ? 2 : n <= 4 ? 3 : 4 }

    let current: Int
    let longest: Int
    let doneToday: Bool
    let hasSessions: Bool
    let days: [Day]
    /// Nil until the recited-words query first succeeds.
    let juz: [JuzProgress]?
    let missedWords: [MissedWord]
    private let rows: [SessionStatsRow]
    private let now: Date
    private let calendar: Calendar

    init(rows: [SessionStatsRow], now: Date, calendar: Calendar, juz: [JuzProgress]? = nil, previousJuz: [JuzProgress]? = nil) {
        self.juz = juz ?? previousJuz
        self.rows = rows; self.now = now; self.calendar = calendar
        missedWords = Self.missedWords(in: rows)
        (current, longest) = HistoryStats.streaks(of: rows.map(\.date), now: now, calendar: calendar)
        hasSessions = !rows.isEmpty
        let today = calendar.startOfDay(for: now)
        var perDay: [Date: Int] = [:]
        for r in rows { perDay[calendar.startOfDay(for: r.date), default: 0] += 1 }
        doneToday = perDay[today] != nil
        days = (0..<Self.calendarDays).reversed().map { i in
            let d = calendar.startOfDay(for: calendar.date(byAdding: .day, value: -i, to: today)!)   // startOfDay: see HistoryStats.streaks
            return Day(date: d, sessions: perDay[d] ?? 0, isToday: i == 0)
        }
    }

    var sessionDaysShown: Int { days.filter { $0.sessions > 0 }.count }

    private static func missedWords(in rows: [SessionStatsRow]) -> [MissedWord] {
        let ranked = HistoryStats.mostMissed(rows, limit: 5).filter { $0.count >= 2 }
        guard !ranked.isEmpty else { return [] }
        let database = RecitationResources.database()
        return ranked.compactMap { flat, count in
            guard database.flatWords.indices.contains(flat),
                  let latest = rows.lazy.filter({ $0.openMistakes.contains(flat) }).max(by: { ($0.date, $0.id) < ($1.date, $1.id) })
            else { return nil }
            let word = database.flatWords[flat]
            guard let surah = SurahNames.all[word.surah] else { return nil }
            let refs = GlyphPicker.word(flat: flat, tone: .normal, database: database)
            // Measuring the run also warms the SVG shape cache before SwiftUI draws the glyphs.
            let width = GlyphRun(refs, px: MissedWord.glyphHeight, width: 0, wraps: false).size.width
            guard width > 0 else { return nil }
            return MissedWord(id: flat, count: count, sessionID: latest.id, surah: surah,
                              verse: word.ayahNumber, position: word.wordIndexInAyah + 1, refs: refs, glyphWidth: width)
        }
    }

    func chart(_ range: Range) -> Chart {
        let n = range.rawValue, today = calendar.startOfDay(for: now)
        let start = calendar.date(byAdding: .day, value: -(n - 1), to: today)!, end = calendar.date(byAdding: .day, value: 1, to: today)!
        let inRange = rows.filter { $0.date >= start && $0.date < end }
        func index(_ d: Date) -> Int { calendar.dateComponents([.day], from: start, to: calendar.startOfDay(for: d)).day ?? 0 }
        let dots = inRange.map { Chart.Point(day: index($0.date), percent: $0.accuracy * 100) }
        let line = HistoryStats.accuracy(inRange, by: .day, calendar: calendar).map { Chart.Point(day: index($0.start), percent: $0.average * 100) }
        // Axis floor follows the lowest score so a weak week still shows; steps of 10, or 20 when the span is tall.
        var lo = min(80, Int((dots.map(\.percent).min() ?? 80) / 10) * 10)
        if 100 - lo > 40 { lo = lo / 20 * 20 }
        let first = line.first?.day ?? 0, last = line.last?.day ?? n - 1
        let domain = first == last ? (first - 1)...(last + 1) : first...last
        let span = last - first, count = line.isEmpty || span == 0 ? 1 : span >= 21 ? 4 : span >= 6 ? 3 : 2
        let labelDays = count == 1 ? [first] : (0..<count).map { first + Int((Double($0) * Double(span) / Double(count - 1)).rounded()) }
        return Chart(start: start, days: n, line: line, dots: dots,
                     average: inRange.isEmpty ? nil : inRange.map(\.accuracy).reduce(0, +) / Double(inRange.count) * 100,
                     change: HistoryStats.change(rows, days: n, now: now, calendar: calendar).map { Int(($0 * 100).rounded()) },
                     ticks: Array(stride(from: lo, through: 100, by: 100 - lo > 40 ? 20 : 10)), domain: domain, labelDays: labelDays)
    }
}

// MARK: Text

extension HistoryText {
    func daysCount(_ n: Int) -> String { s("\(n) days") }
    func percent(_ p: Double) -> String { (p / 100).formatted(.percent.precision(.fractionLength(0)).locale(locale)) }
    func longest(_ n: Int) -> String { s("Longest \(daysCount(n))") }
    func points(_ n: Int, range: DashboardModel.Range) -> String {
        let signed = n > 0 ? "+" + num(n) : n < 0 ? "−" + num(-n) : num(0)
        return range == .week ? s("\(signed) pts vs last week") : s("\(signed) pts vs last month")
    }
    /// Exact to a tenth: "96.6%". Used by the hover readout, where the axis is too coarse.
    func exactPercent(_ p: Double) -> String { (p / 100).formatted(.percent.precision(.fractionLength(1)).locale(locale)) }
    func readout(_ c: DashboardModel.Chart, _ p: DashboardModel.Chart.Point) -> String {
        s("\(axisDate(c.date(of: p, calendar: calendar))), \(exactPercent(p.percent))")
    }
    func axisDate(_ d: Date) -> String { d.formatted(Date.FormatStyle(locale: locale, calendar: calendar).month(.abbreviated).day()) }
    var today: String { s("Today") }
    func sessionsCount(_ n: Int) -> String { s("\(n) sessions") }
    /// One calendar cell for VoiceOver: "Today, Wednesday 11 November, 2 sessions".
    func dayLabel(_ d: DashboardModel.Day) -> String {
        let date = d.date.formatted(Date.FormatStyle(locale: locale, calendar: calendar).weekday(.wide).month(.wide).day())
        let base = s("\(date), \(sessionsCount(d.sessions))")
        return d.isToday ? s("\(today), \(base)") : base
    }

    var juzRecited: String { s("Juz recited") }
    func juzNumber(_ n: Int) -> String { s("Juz \(num(n))") }
    func juzCount(_ progress: [JuzProgress]) -> String {
        s("\(num(progress.filter(\.isCounted).count)) of \(num(JuzProgress.numbers.count))")
    }
    func juzAccessibilityValue(_ progress: [JuzProgress]) -> String {
        let completed = progress.indices.filter { progress[$0].isCounted }.map { num($0 + 1) }
        let partial = progress.enumerated().compactMap { index, juz -> String? in
            guard juz.recited > 0, juz.total > 0, !juz.isCounted else { return nil }
            let tenths = juz.recited * 1000 / juz.total
            let percent = tenths == 0 ? s("less than \(exactPercent(0.1))") : exactPercent(Double(tenths) / 10)
            return s("\(juzNumber(index + 1)), \(percent)")
        }.formatted(.list(type: .and).locale(locale))
        guard !completed.isEmpty else { return partial }
        let numbers = completed.formatted(.list(type: .and).locale(locale))
        let summary = s("Completed juz: \(numbers)")
        return partial.isEmpty ? summary : "\(summary). \(partial)"
    }

    var mostMissedTitle: String { s("Words you miss most") }
    func missedCount(_ n: Int) -> String { s("Times missed: \(num(n))") }
    func missedWordLabel(_ word: DashboardModel.MissedWord, surah: String, verse: String) -> String {
        let position = s("word \(num(word.position))")
        return "\(surah), \(verse), \(position), \(missedCount(word.count))"
    }

    func streakLabel(_ m: DashboardModel) -> String {
        m.current == 0 ? s("No streak. \(longest(m.longest))") : s("Streak \(daysCount(m.current)). \(longest(m.longest))")
    }
    func calendarLabel(_ m: DashboardModel) -> String { s("Last 5 weeks, \(daysCount(m.sessionDaysShown)) with a session") }
    func chartLabel(_ c: DashboardModel.Chart, range: DashboardModel.Range) -> String {
        guard let avg = c.average else { return s("Average accuracy. No sessions in the last \(daysCount(range.rawValue))") }
        let base = s("Average accuracy \(percent(avg)) over the last \(daysCount(range.rawValue)).")
        return c.change.map { base + " " + points($0, range: range) } ?? base
    }
}

// MARK: Views

/// Variant B: a full-width band at the top of History. Streak card with a 5-week calendar, accuracy card with axes, session dots and a 7/30-day toggle.
struct HistoryDashboard: View {
    let model: DashboardModel
    var onOpenSession: (Int64) -> Void = { _ in }
    @Environment(\.locale) private var envLocale
    @Environment(\.layoutDirection) private var direction
    @State private var range = DashboardModel.Range.month
    @State private var selected: Int?  // index in the chart's line: the hovered or arrow-keyed point
    @FocusState private var chartFocused: Bool
    @FocusState private var focusedWord: Int?
    @ScaledMetric(relativeTo: .callout) private var dot: CGFloat = 16
    @ScaledMetric(relativeTo: .callout) private var chartHeight: CGFloat = 150

    private var text: HistoryText {
        HistoryText(language: envLocale.language.languageCode?.identifier == "ar" ? .arabic : .english, digits: AppSettings.shared.digitStyle)
    }

    var body: some View {
        let text = text, chart = model.chart(range)
        VStack(spacing: 12) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 12) { streakCard(text); accuracyCard(text, chart).frame(minWidth: 300) }.fixedSize(horizontal: false, vertical: true)  // both cards as tall as the taller
                VStack(spacing: 12) { streakCard(text); accuracyCard(text, chart) }
            }
            if let juz = model.juz { juzCard(text, juz) }
            if !model.missedWords.isEmpty { missedWordsSection(text) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Progress"))
    }

    private func missedWordsSection(_ text: HistoryText) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: text.mostMissedTitle).font(.headline).foregroundStyle(Theme.text)
                .accessibilityAddTraits(.isHeader)
            HStack(spacing: 8) {
                ForEach(model.missedWords) { word in
                    let surah = text.language == .arabic ? word.surah.arabic : word.surah.transliteration
                    let verse = text.s("Verse \(text.num(word.verse))")
                    Button { onOpenSession(word.sessionID) } label: {
                        KitCard(selected: focusedWord == word.id) {
                            VStack(spacing: 4) {
                                GeometryReader { geo in
                                    let height = DashboardModel.MissedWord.glyphHeight
                                    GlyphText(refs: word.refs, px: height * min(1, geo.size.width / word.glyphWidth), wraps: false)
                                        .environment(\.layoutDirection, .leftToRight)
                                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                                }
                                .frame(height: DashboardModel.MissedWord.glyphHeight)
                                .accessibilityHidden(true)
                                VStack(spacing: 0) {
                                    Text(verbatim: surah)
                                    Text(verbatim: verse)
                                }
                                .font(.caption).foregroundStyle(Theme.textSecondary)
                                .lineLimit(1).minimumScaleFactor(0.7)
                                Text(verbatim: "×" + text.num(word.count))
                                    .font(.callout.weight(.semibold)).foregroundStyle(Theme.bad)
                                    .environment(\.layoutDirection, .leftToRight)
                            }
                            .padding(.horizontal, 4).padding(.vertical, 8)
                            .frame(minWidth: 0, maxWidth: .infinity)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .focused($focusedWord, equals: word.id)
                    .accessibilityLabel(Text(verbatim: text.missedWordLabel(word, surah: surah, verse: verse)))
                    .accessibilityAddTraits(.isButton)
                    .accessibilityHint(Text(verbatim: text.opensSession))
                }
            }
        }
    }

    private func juzCard(_ text: HistoryText, _ juz: [JuzProgress]) -> some View {
        let count = text.juzCount(juz)
        return KitCard {
            VStack(spacing: 6) {
                HStack(alignment: .firstTextBaseline) {
                    Text(verbatim: text.juzRecited).font(.callout).foregroundStyle(Theme.textSecondary)
                    Spacer()
                    Text(verbatim: count).font(.title.weight(.semibold)).foregroundStyle(Theme.text)
                }
                HStack(spacing: 2) {
                    ForEach(juz.indices, id: \.self) { i in
                        GeometryReader { geo in
                            Theme.raised.overlay(alignment: .leading) {
                                Theme.goldInk.frame(width: geo.size.width * CGFloat(juz[i].fill))
                            }
                            .clipShape(RoundedRectangle(cornerRadius: 2))
                        }
                    }
                }
                .frame(height: 12)
                HStack {
                    Text(verbatim: text.juzNumber(JuzProgress.numbers.lowerBound))
                    Spacer()
                    Text(verbatim: text.juzNumber(JuzProgress.numbers.upperBound))
                }
                .font(.subheadline).foregroundStyle(Theme.textSecondary)
            }
            .padding(16)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(text.s("\(text.juzRecited), \(count)"))
        .accessibilityValue(text.juzAccessibilityValue(juz))
    }

    // MARK: Streak

    private func streakCard(_ text: HistoryText) -> some View {
        let m = model
        return KitCard {
            VStack(alignment: .leading, spacing: 2) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Streak").font(.callout).foregroundStyle(Theme.textSecondary)
                    Text(text.daysCount(m.current)).font(.title.weight(.semibold)).foregroundStyle(m.current == 0 ? Theme.textTertiary : Theme.goldInk)
                    Group { if m.current == 0 { Text("Recite once to start your streak") } else { Text(verbatim: text.longest(m.longest)) } }
                        .font(.callout).foregroundStyle(Theme.textSecondary).fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(text.streakLabel(m))
                Spacer(minLength: 10)
                grid(m, text: text)
                Text("Last 5 weeks").font(.callout).foregroundStyle(Theme.textSecondary).padding(.top, 8)
            }
            .padding(16)
            .frame(maxHeight: .infinity, alignment: .top)
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private func grid(_ m: DashboardModel, text: HistoryText) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(0..<5, id: \.self) { row in
                HStack(spacing: 6) { ForEach(0..<7, id: \.self) { cell(m.days[row * 7 + $0], text: text) } }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(text.calendarLabel(m))
    }

    /// GitHub-style: a neutral dot for no sessions, then four steps of gold, stronger with more sessions that day.
    private func cell(_ d: DashboardModel.Day, text: HistoryText) -> some View {
        Circle()
            .fill(d.level == 0 ? Theme.raised : Theme.goldInk.opacity([0, 0.45, 0.6, 0.8, 1][d.level]))  // from 0.45: fainter is lost against an empty day on light
            .frame(width: dot, height: dot)
            .padding(2)
            .overlay(Circle().strokeBorder(d.isToday ? Theme.text : .clear, lineWidth: 1.5))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(text.dayLabel(d))
    }

    // MARK: Accuracy

    private func accuracyCard(_ text: HistoryText, _ chart: DashboardModel.Chart) -> some View {
        let title = Text("Average accuracy").font(.callout).foregroundStyle(Theme.textSecondary)
        let toggle = KitSegmentedControl(options: [(DashboardModel.Range.week, "7 days"), (.month, "30 days")], selection: $range).fixedSize()
        return KitCard {
            VStack(alignment: .leading, spacing: 6) {
                ViewThatFits(in: .horizontal) {  // at large type or in Arabic the toggle drops under the title instead of clipping
                    HStack(alignment: .center) { title; Spacer(minLength: 8); toggle }
                    VStack(alignment: .leading, spacing: 6) { title; toggle }
                }
                HStack(alignment: .firstTextBaseline) {
                    Text(chart.average.map(text.percent) ?? "—").font(.title.weight(.semibold)).foregroundStyle(chart.average == nil ? Theme.textTertiary : Theme.good)
                    Spacer(minLength: 8)
                    if let c = chart.change {
                        Text(text.points(c, range: range)).font(.callout).foregroundStyle(c < 0 ? Theme.bad : Theme.good)
                    }
                }
                chartView(chart, text: text)
                    .frame(height: chartHeight)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(text.chartLabel(chart, range: range))
                    .accessibilityValue(selected.flatMap { chart.line.indices.contains($0) ? text.readout(chart, chart.line[$0]) : nil } ?? "")
                    .accessibilityHint(chart.isEmpty ? "" : String(localized: "Use the left and right arrow keys to read each day", bundle: text.language.bundle, locale: text.locale))
                    .focusable(!chart.isEmpty)
                    .focused($chartFocused)
                    .focusEffectDisabled()
                    .onKeyPress(keys: [.leftArrow, .rightArrow]) { press in
                        // Left is toward the older end in English and the newer end in Arabic, like the picture.
                        let delta = (press.key == .leftArrow ? -1 : 1) * (direction == .rightToLeft ? -1 : 1)
                        selected = chart.step(from: selected, by: delta)
                        return .handled
                    }
                    .onChange(of: chartFocused) { _, on in if !on { selected = nil } }
                    .onChange(of: range) { _, _ in selected = nil }
                if !chart.isEmpty { axisLabels(chart, text: text) }
            }
            .padding(16)
            .frame(maxHeight: .infinity, alignment: .top)
        }
    }

    /// A few evenly spaced days under the plot, oldest on the left in English and on the right in Arabic.
    private func axisLabels(_ c: DashboardModel.Chart, text: HistoryText) -> some View {
        let days = direction == .rightToLeft ? Array(c.labelDays.reversed()) : c.labelDays
        func label(_ day: Int) -> String { day == c.days - 1 ? text.today : text.axisDate(Calendar.current.date(byAdding: .day, value: day, to: c.start) ?? c.start) }
        return HStack(spacing: 0) {
            if days.count == 1 { Spacer(); Text(label(days[0])); Spacer() }
            else { ForEach(days.indices, id: \.self) { i in Text(label(days[i])); if i < days.count - 1 { Spacer(minLength: 4) } } }
        }
        .font(.subheadline).foregroundStyle(Theme.textSecondary).lineLimit(1)
        .padding(direction == .rightToLeft ? .trailing : .leading, 28)  // the plot starts after the y-axis labels
        .environment(\.layoutDirection, .leftToRight)
        .accessibilityHidden(true)
    }

    private func chartView(_ c: DashboardModel.Chart, text: HistoryText) -> some View {
        // Newest on the right in English, on the left in Arabic (#68); the chart is flipped by hand rather than by layout direction.
        let rtl = direction == .rightToLeft, mirror = c.domain.lowerBound + c.domain.upperBound
        func x(_ day: Int) -> Int { rtl ? mirror - day : day }
        let lo = c.ticks.first ?? 80
        let picked = selected.flatMap { c.line.indices.contains($0) ? c.line[$0] : nil }
        return Chart {
            ForEach(0..<c.line.count, id: \.self) { i in
                let p = c.line[i]
                AreaMark(x: .value("Day", x(p.day)), yStart: .value("Floor", Double(lo)), yEnd: .value("Accuracy", p.percent)).foregroundStyle(Theme.good.opacity(0.14))
                LineMark(x: .value("Day", x(p.day)), y: .value("Accuracy", p.percent)).foregroundStyle(Theme.good).lineStyle(StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
            }
            if let p = picked {
                RuleMark(x: .value("Day", x(p.day))).foregroundStyle(Theme.line).lineStyle(StrokeStyle(lineWidth: 1))
                PointMark(x: .value("Day", x(p.day)), y: .value("Accuracy", p.percent)).symbolSize(90).foregroundStyle(Theme.text)
            }
            ForEach(0..<c.dots.count, id: \.self) { i in
                PointMark(x: .value("Day", x(c.dots[i].day)), y: .value("Accuracy", c.dots[i].percent)).symbolSize(26).foregroundStyle(Theme.good)
            }
        }
        .chartXScale(domain: c.domain)
        .chartOverlay { proxy in
            GeometryReader { geo in
                let plot = proxy.plotFrame.map { geo[$0] } ?? .zero
                Color.clear.contentShape(Rectangle())
                    .onContinuousHover { phase in
                        switch phase {
                        case .active(let at):
                            guard let v: Int = proxy.value(atX: at.x - plot.minX) else { return }
                            selected = c.nearestIndex(toDay: rtl ? mirror - v : v)
                        case .ended: selected = nil
                        }
                    }
                if let p = picked, let px = proxy.position(forX: x(p.day)) {
                    // Kept inside the plot so it never leaves the card, whichever end the point is at.
                    let half: CGFloat = 62
                    Text(text.readout(c, p)).environment(\.layoutDirection, direction).font(.callout.weight(.semibold)).foregroundStyle(Theme.text).lineLimit(1).minimumScaleFactor(0.7)
                        .padding(.horizontal, 8).padding(.vertical, 4).frame(width: half * 2)
                        .background(RoundedRectangle(cornerRadius: 8).fill(Theme.background).overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.line)))
                        .position(x: min(max(px + plot.minX, half), geo.size.width - half), y: 12)
                        .allowsHitTesting(false)
                }
            }
        }
        .chartYScale(domain: lo...100)
        .chartYAxis {
            AxisMarks(position: rtl ? .trailing : .leading, values: c.ticks) { v in
                AxisGridLine().foregroundStyle(Theme.raised)
                AxisValueLabel { if let t = v.as(Int.self) { Text(text.num(t)).font(.subheadline).foregroundStyle(Theme.textSecondary) } }
            }
        }
        .chartXAxis(.hidden)
        .overlay {
            if c.isEmpty {
                Text(model.hasSessions ? LocalizedStringKey("No sessions in this period") : LocalizedStringKey("Your accuracy trend appears after your first session"))
                    .font(.callout).foregroundStyle(Theme.textSecondary).multilineTextAlignment(.center).padding(.horizontal, 24)
            }
        }
        .environment(\.layoutDirection, .leftToRight)
    }
}

/// Loads the dashboard stats and reloads when a session finishes saving, a mark changes, or the day changes.
struct HistoryDashboardSlot: View {
    let hasSessions: Bool
    var store: SessionStore?
    var pending: PendingSession?
    var onOpenSession: (Int64) -> Void = { _ in }
    @State private var model: DashboardModel?
    @State private var day = Calendar.current.startOfDay(for: Date())
    @State private var marks = 0  // bumped when a mark-correct changes a score (the session screen is a different view)

    var body: some View {
        Group {
            if let m = model ?? (hasSessions ? nil : DashboardModel(rows: [], now: Date(), calendar: .current)) { HistoryDashboard(model: m, onOpenSession: onOpenSession) } else { Color.clear.frame(height: 200) }  // keeps the list from jumping
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in day = Calendar.current.startOfDay(for: Date()) }  // past midnight the streak and windows move on
        .onReceive(NotificationCenter.default.publisher(for: .sessionMarksChanged)) { _ in marks += 1 }
        .task(id: Reload(pending: pending, store: store.map(ObjectIdentifier.init), hasSessions: hasSessions, day: day, marks: marks)) {
            guard pending == nil else { return }  // the placeholder row is still saving
            // Off the main actor, on a private read-only connection: the queries read every session, which is slow for a big history.
            let path = store?.filePath, previousJuz = model?.juz
            // In-memory fixtures are visible only through their owning connection.
            let memoryRows = path == nil ? (try? store?.statsRows()) ?? [] : []
            let memoryFlats = path == nil ? try? store?.recitedFlats() : nil
            let loaded = await Task.detached(priority: .userInitiated) {
                let data = path.flatMap { try? SessionStore.dashboardData(reading: $0) }
                let juz = (data?.recitedFlats ?? memoryFlats).map(Self.juzProgress)
                return DashboardModel(rows: data?.rows ?? memoryRows, now: Date(), calendar: .current, juz: juz, previousJuz: previousJuz)
            }.value
            guard !Task.isCancelled else { return }
            model = loaded
        }
    }

    nonisolated private static func juzProgress(_ flats: [Int]) -> [JuzProgress] {
        flats.isEmpty ? JuzProgress.empty : JuzProgress.measure(recitedFlats: flats, juzByFlat: JuzTable.byFlat)
    }

    private struct Reload: Hashable { var pending: PendingSession?; var store: ObjectIdentifier?; var hasSessions: Bool; var day: Date; var marks: Int }
}

extension Notification.Name {
    /// Posted after "I said it right" or its Undo changes a session's score, so the History banner reloads.
    static let sessionMarksChanged = Notification.Name("sessionMarksChanged")
}
