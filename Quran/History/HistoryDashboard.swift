import SwiftUI
import Charts

// MARK: Model

/// What the History banner shows (#33, #34): streak numbers, a 5-week calendar, and the accuracy chart for 7 or 30 days.
/// Pure: built from `SessionStatsRow`s with the calendar and "now" passed in. Session duration is never shown.
nonisolated struct DashboardModel {
    enum Range: Int, CaseIterable { case week = 7, month = 30 }
    enum Cell { case empty, session, streak }
    struct Day { var date: Date; var cell: Cell; var isToday: Bool }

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
        var isEmpty: Bool { dots.isEmpty }
    }

    static let calendarDays = 35

    let current: Int
    let longest: Int
    let doneToday: Bool
    let hasSessions: Bool
    let days: [Day]
    private let rows: [SessionStatsRow]
    private let now: Date
    private let calendar: Calendar

    init(rows: [SessionStatsRow], now: Date, calendar: Calendar) {
        self.rows = rows; self.now = now; self.calendar = calendar
        (current, longest) = HistoryStats.streaks(of: rows.map(\.date), now: now, calendar: calendar)
        hasSessions = !rows.isEmpty
        let today = calendar.startOfDay(for: now)
        let sessionDays = Set(rows.map { calendar.startOfDay(for: $0.date) })
        doneToday = sessionDays.contains(today)
        let end = doneToday ? today : calendar.date(byAdding: .day, value: -1, to: today)!
        let streakDays = Set((0..<current).map { calendar.date(byAdding: .day, value: -$0, to: end)! })
        days = (0..<Self.calendarDays).reversed().map { i in
            let d = calendar.date(byAdding: .day, value: -i, to: today)!
            return Day(date: d, cell: streakDays.contains(d) ? .streak : sessionDays.contains(d) ? .session : .empty, isToday: i == 0)
        }
    }

    var sessionDaysShown: Int { days.filter { $0.cell != .empty }.count }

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
        return Chart(start: start, days: n, line: line, dots: dots,
                     average: inRange.isEmpty ? nil : inRange.map(\.accuracy).reduce(0, +) / Double(inRange.count) * 100,
                     change: HistoryStats.change(rows, days: n, now: now, calendar: calendar).map { Int(($0 * 100).rounded()) },
                     ticks: Array(stride(from: lo, through: 100, by: 100 - lo > 40 ? 20 : 10)))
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
    func axisDate(_ d: Date) -> String { d.formatted(Date.FormatStyle(locale: locale, calendar: calendar).month(.abbreviated).day()) }
    var today: String { s("Today") }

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
    @Environment(\.locale) private var envLocale
    @Environment(\.layoutDirection) private var direction
    @State private var range = DashboardModel.Range.month
    @ScaledMetric(relativeTo: .callout) private var dot: CGFloat = 14
    @ScaledMetric(relativeTo: .callout) private var chartHeight: CGFloat = 150

    private var text: HistoryText {
        HistoryText(language: envLocale.language.languageCode?.identifier == "ar" ? .arabic : .english, digits: AppSettings.shared.digitStyle)
    }

    var body: some View {
        let text = text, chart = model.chart(range)
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 12) { streakCard(text); accuracyCard(text, chart).frame(minWidth: 300) }
            VStack(spacing: 12) { streakCard(text); accuracyCard(text, chart) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Progress"))
    }

    // MARK: Streak

    private func streakCard(_ text: HistoryText) -> some View {
        let m = model, empty = !m.hasSessions
        return KitCard {
            VStack(alignment: .leading, spacing: 2) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Streak").font(.callout).foregroundStyle(Theme.textSecondary)
                    Text(text.daysCount(m.current)).font(.title.weight(.semibold)).foregroundStyle(m.current == 0 ? Theme.textTertiary : Theme.gold)
                    Group { if m.current == 0 { Text("Recite once to start your streak") } else { Text(verbatim: text.longest(m.longest)) } }
                        .font(.callout).foregroundStyle(Theme.textSecondary).fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(text.streakLabel(m))
                grid(m, text: text).padding(.top, 8)
                Text("Last 5 weeks").font(.callout).foregroundStyle(Theme.textSecondary).padding(.top, 6)
            }
            .padding(16)
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private func grid(_ m: DashboardModel, text: HistoryText) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(0..<5, id: \.self) { row in
                HStack(spacing: 6) { ForEach(0..<7, id: \.self) { cell(m.days[row * 7 + $0]) } }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(text.calendarLabel(m))
    }

    private func cell(_ d: DashboardModel.Day) -> some View {
        Circle()
            .fill(d.cell == .streak ? Theme.gold : d.cell == .session ? Theme.line : .clear)
            .overlay(Circle().strokeBorder(d.cell == .streak ? Theme.gold : Theme.line, lineWidth: 1.5))
            .frame(width: dot, height: dot)
            .padding(2)
            .overlay(Circle().strokeBorder(d.isToday ? Theme.text : .clear, lineWidth: 1.5))
    }

    // MARK: Accuracy

    private func accuracyCard(_ text: HistoryText, _ chart: DashboardModel.Chart) -> some View {
        KitCard {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Average accuracy").font(.callout).foregroundStyle(Theme.textSecondary)
                    Spacer(minLength: 8)
                    KitSegmentedControl(options: [(DashboardModel.Range.week, "7 days"), (.month, "30 days")], selection: $range).frame(width: 190)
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
                    .padding(.bottom, 2)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(text.chartLabel(chart, range: range))
                if !chart.isEmpty { axisLabels(chart, text: text) }
            }
            .padding(16)
        }
    }

    /// Oldest day and "Today" under the plot: oldest on the left in English, on the right in Arabic.
    private func axisLabels(_ c: DashboardModel.Chart, text: HistoryText) -> some View {
        let oldest = Text(text.axisDate(c.start)), newest = Text(text.today)
        return HStack { if direction == .rightToLeft { newest; Spacer(); oldest } else { oldest; Spacer(); newest } }
            .font(.subheadline).foregroundStyle(Theme.textSecondary)
            .environment(\.layoutDirection, .leftToRight)
            .accessibilityHidden(true)
    }

    private func chartView(_ c: DashboardModel.Chart, text: HistoryText) -> some View {
        // Newest on the right in English, on the left in Arabic (#68); the chart is flipped by hand rather than by layout direction.
        let rtl = direction == .rightToLeft, last = c.days - 1
        func x(_ day: Int) -> Int { rtl ? last - day : day }
        let lo = c.ticks.first ?? 80
        return Chart {
            ForEach(0..<c.line.count, id: \.self) { i in
                let p = c.line[i]
                AreaMark(x: .value("Day", x(p.day)), yStart: .value("Floor", Double(lo)), yEnd: .value("Accuracy", p.percent)).foregroundStyle(Theme.good.opacity(0.14))
                LineMark(x: .value("Day", x(p.day)), y: .value("Accuracy", p.percent)).foregroundStyle(Theme.good).lineStyle(StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
            }
            ForEach(0..<c.dots.count, id: \.self) { i in
                PointMark(x: .value("Day", x(c.dots[i].day)), y: .value("Accuracy", c.dots[i].percent)).symbolSize(26).foregroundStyle(Theme.good)
            }
        }
        .chartXScale(domain: 0...last, range: .plotDimension(padding: 8))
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

/// Loads the stats rows (light, no words or audio) and shows the banner; reloads when a session finishes saving.
struct HistoryDashboardSlot: View {
    let hasSessions: Bool
    var store: SessionStore?
    var pending: PendingSession?
    @State private var model: DashboardModel?

    var body: some View {
        Group {
            if let m = model ?? (hasSessions ? nil : Self.empty) { HistoryDashboard(model: m) } else { Color.clear.frame(height: 200) }  // keeps the list from jumping
        }
        .task(id: Reload(pending: pending, store: store.map(ObjectIdentifier.init), hasSessions: hasSessions)) {
            guard pending == nil else { return }  // the placeholder row is still saving
            model = DashboardModel(rows: (try? store?.statsRows()) ?? [], now: Date(), calendar: .current)
        }
    }

    private struct Reload: Hashable { var pending: PendingSession?; var store: ObjectIdentifier?; var hasSessions: Bool }
    private static let empty = DashboardModel(rows: [], now: Date(), calendar: .current)
}
