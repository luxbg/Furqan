import SwiftUI
import SQLite3
import AVFoundation
import Observation

// MARK: Names

nonisolated struct SurahInfo: Equatable {
    let arabic: String
    let transliteration: String
    let translation: String
}

/// Surah names from `quran.sqlite` (`surahs` table), read once. Translations are English only.
nonisolated enum SurahNames {
    static let all: [Int: SurahInfo] = load()

    static func load(bundle: Bundle = .main) -> [Int: SurahInfo] {
        var db: OpaquePointer?
        guard let url = bundle.url(forResource: "quran", withExtension: "sqlite"),
              sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { return [:] }
        defer { sqlite3_close(db) }
        var st: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT number, name_arabic, name_simple, name_translation FROM surahs", -1, &st, nil) == SQLITE_OK else { return [:] }
        defer { sqlite3_finalize(st) }
        var out: [Int: SurahInfo] = [:]
        func text(_ c: Int32) -> String { sqlite3_column_text(st, c).map { String(cString: $0) } ?? "" }
        while sqlite3_step(st) == SQLITE_ROW {
            out[Int(sqlite3_column_int(st, 0))] = SurahInfo(arabic: text(1), transliteration: text(2), translation: text(3))
        }
        return out
    }
}

/// A word's place in the text.
nonisolated struct VersePosition: Equatable {
    var surah: Int
    var ayah: Int
}

// MARK: Rows and days

/// A session being saved after Stop: shown as a placeholder row until the store has it.
nonisolated struct PendingSession: Equatable, Hashable {
    var date: Date
    var firstFlat: Int
    var lastFlat: Int
}

/// One History row: a saved session, or the placeholder for one still being saved.
nonisolated struct HistoryRow: Identifiable, Equatable {
    static let savingID: Int64 = -1

    var record: SessionRecord
    var mistakeCount: Int
    var markedCount = 0
    var isSaving = false
    var first: VersePosition
    var last: VersePosition

    var id: Int64 { isSaving ? Self.savingID : record.id }
    var percent: Int { Int((record.accuracy * 100).rounded()) }
    var hasRecording: Bool { record.audioPath != nil && !isSaving }
    var isOneSurah: Bool { first.surah == last.surah }

    init(_ item: SessionListItem, locate: (Int) -> VersePosition) {
        record = item.record; mistakeCount = item.mistakeCount; markedCount = item.markedCount
        first = locate(item.record.firstFlat); last = locate(item.record.lastFlat)
    }

    init(_ pending: PendingSession, locate: (Int) -> VersePosition) {
        record = SessionRecord(date: pending.date, firstFlat: pending.firstFlat, lastFlat: pending.lastFlat, firstPage: 0, lastPage: 0, accuracy: 0, durationSeconds: 0)
        mistakeCount = 0; isSaving = true
        first = locate(pending.firstFlat); last = locate(pending.lastFlat)
    }
}

nonisolated struct HistoryDay: Identifiable, Equatable {
    var start: Date
    var rows: [HistoryRow]
    var id: Date { start }
}

nonisolated enum HistoryDays {
    /// Rows already newest first, grouped by calendar day.
    static func group(_ rows: [HistoryRow], calendar: Calendar = .current) -> [HistoryDay] {
        var days: [HistoryDay] = []
        for row in rows {
            let start = calendar.startOfDay(for: row.record.date)
            if days.last?.start == start { days[days.count - 1].rows.append(row) } else { days.append(HistoryDay(start: start, rows: [row])) }
        }
        return days
    }

    /// Whole days from `day` to `now` (0 = today).
    static func daysAgo(_ day: Date, now: Date, calendar: Calendar) -> Int {
        calendar.dateComponents([.day], from: calendar.startOfDay(for: day), to: calendar.startOfDay(for: now)).day ?? 0
    }
}

// MARK: Text

/// Every string a row shows, in one place: the language's own bundle (so both languages are testable) and the digit style.
nonisolated struct HistoryText {
    var language: AppLanguage
    var digits: DigitStyle = .western
    var calendar: Calendar = .current

    var locale: Locale { digits.locale(from: language.locale) }
    /// Page numbers are Arabic-Indic in Arabic whatever the digit style says.
    var pageLocale: Locale { language == .arabic ? Locale(identifier: "ar@numbers=arab") : language.locale }

    func s(_ key: String.LocalizationValue) -> String { String(localized: key, bundle: language.bundle, locale: locale) }
    func num(_ n: Int, _ l: Locale? = nil) -> String { n.formatted(.number.grouping(.never).locale(l ?? locale)) }

    // Days
    func dayTitle(_ day: Date, now: Date) -> (title: String, detail: String?) {
        let ago = HistoryDays.daysAgo(day, now: now, calendar: calendar)
        func f(_ style: Date.FormatStyle) -> String { day.formatted(style.locale(locale)) }
        let base = Date.FormatStyle(locale: locale, calendar: calendar)
        if ago <= 1 {
            let r = RelativeDateTimeFormatter()
            r.locale = locale; r.calendar = calendar; r.dateTimeStyle = .named; r.formattingContext = .beginningOfSentence
            return (r.localizedString(from: DateComponents(day: -ago)), f(base.day().month(.wide)))
        }
        if ago <= 6 { return (f(base.weekday(.wide)), f(base.day().month(.wide))) }
        let sameYear = calendar.isDate(day, equalTo: now, toGranularity: .year)
        return (sameYear ? f(base.day().month(.wide)) : f(base.day().month(.wide).year()), nil)
    }

    func time(_ date: Date) -> String { date.formatted(Date.FormatStyle(locale: locale, calendar: calendar).hour().minute()) }

    // Row
    func name(_ r: HistoryRow) -> String {
        let n = SurahNames.all
        let a = n[r.first.surah]?.arabic ?? ""
        return r.isOneSurah ? a : a + " – " + (n[r.last.surah]?.arabic ?? "")
    }

    /// English UI only: "Al-Mulk · The Sovereignty". The Arabic UI shows the Arabic name alone.
    func translation(_ r: HistoryRow) -> String? {
        guard language != .arabic else { return nil }
        let n = SurahNames.all
        guard let a = n[r.first.surah] else { return nil }
        if r.isOneSurah {
            func key(_ x: String) -> String { x.lowercased().filter(\.isLetter) }
            return key(a.transliteration) == key(a.translation) ? a.transliteration : a.transliteration + " · " + a.translation  // "Ya-Sin · Ya Sin" says it twice
        }
        return a.transliteration + " – " + (n[r.last.surah]?.transliteration ?? "")
    }

    func verses(_ r: HistoryRow) -> String {
        if !r.isOneSurah { return "\(num(r.first.surah)):\(num(r.first.ayah)) – \(num(r.last.surah)):\(num(r.last.ayah))" }
        if r.first.ayah == r.last.ayah { return s("Verse \(num(r.first.ayah))") }
        return s("Verses \(num(r.first.ayah))–\(num(r.last.ayah))")
    }

    func pages(_ r: HistoryRow) -> String {
        let a = r.record.firstPage, b = r.record.lastPage
        if a == b { return s("Page \(num(a, pageLocale))") }
        return s("Pages \(num(a, pageLocale))–\(num(b, pageLocale))")
    }

    func marked(_ n: Int) -> String? { n == 0 ? nil : s("\(n) marked correct") }
    func mistakes(_ n: Int) -> String { n == 0 ? s("No mistakes") : s("\(n) mistakes") }

    var saving: String { s("Saving…") }
    var scoring: String { s("Scoring…") }
    var noRecording: String { s("No recording") }
    var playRecording: String { s("Play recording") }
    var pauseRecording: String { s("Pause recording") }
    var opensSession: String { s("Opens the session") }

    /// The one VoiceOver label of a row: what, how well, where, when.
    func label(_ r: HistoryRow, now: Date) -> String {
        let title = [name(r), translation(r), verses(r)].compactMap { $0 }.joined(separator: ", ")
        if r.isSaving { return title + ". " + s("Saving, not available yet") }
        let day = dayTitle(r.record.date, now: now).title
        return [title, pages(r), s("Score \(r.percent) percent"), [mistakes(r.mistakeCount), marked(r.markedCount)].compactMap { $0 }.joined(separator: ", "), time(r.record.date) + ", " + day,
                r.hasRecording ? nil : noRecording].compactMap { $0 }.joined(separator: ". ")
    }
}

// MARK: Model

/// Loads the list in pages from the store as the reader scrolls.
@MainActor @Observable
final class HistoryListModel {
    private(set) var items: [SessionListItem] = []
    private(set) var reachedEnd = false
    private(set) var failed = false
    @ObservationIgnored private let store: SessionStore
    @ObservationIgnored private let pageSize: Int

    init(store: SessionStore, pageSize: Int = 40) { self.store = store; self.pageSize = pageSize }

    func reload() {
        items = []; reachedEnd = false; failed = false
        loadMore()
    }

    func loadMore() {
        guard !reachedEnd else { return }
        let cursor = items.last.map { SessionCursor(date: $0.record.date, id: $0.record.id) }
        do {
            let page = try store.sessionList(limit: pageSize, after: cursor)
            items += page
            reachedEnd = page.count < pageSize
        } catch {
            failed = true; reachedEnd = true
        }
    }
}

/// Plays one recording at a time. A missing or unreadable file just does not play.
@MainActor @Observable
final class RecordingPlayer: NSObject, AVAudioPlayerDelegate {
    private(set) var playingID: Int64?
    @ObservationIgnored private var player: AVAudioPlayer?
    @ObservationIgnored private let folder: () -> URL?

    init(folder: @escaping () -> URL? = { try? RecordingStore.existingFolder() }) { self.folder = folder }

    func toggle(id: Int64, audioPath: String, in bar: RecitationBarState? = nil) {
        if playingID == id { stop(); return }
        stop()
        guard !MicUse.shared.refusePlayback(in: bar) else { return }
        guard let url = folder()?.appendingPathComponent(audioPath), let p = try? AVAudioPlayer(contentsOf: url) else { return }
        p.delegate = self
        guard p.play() else { return }
        player = p; playingID = id
    }

    func stop() { player?.stop(); player = nil; playingID = nil }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in self.stop() }
    }
}

// MARK: View

/// The History session list (#32): sessions grouped by day, one score-first card each. One tab stop; Up/Down/Home/End move,
/// Return opens the session, Space plays its recording.
struct HistorySessionList: View {
    let store: SessionStore
    var pending: PendingSession?
    let onOpen: (Int64) -> Void

    @Environment(\.locale) private var envLocale
    @State private var model: HistoryListModel
    @Environment(RecitationBarState.self) private var readingBar: RecitationBarState?
    @State private var player = RecordingPlayer()
    @State private var cursor: Int64?
    @State private var hovered: Int64?
    @FocusState private var focused: Bool

    init(store: SessionStore, pending: PendingSession? = nil, onOpen: @escaping (Int64) -> Void) {
        self.store = store; self.pending = pending; self.onOpen = onOpen
        _model = State(initialValue: HistoryListModel(store: store))
    }

    private var text: HistoryText {
        HistoryText(language: envLocale.language.languageCode?.identifier == "ar" ? .arabic : .english, digits: AppSettings.shared.digitStyle)
    }

    private static let database = RecitationResources.database()

    private static func locate(_ flat: Int) -> VersePosition {
        let words = database.flatWords
        guard !words.isEmpty else { return VersePosition(surah: 1, ayah: 1) }
        let w = words[min(max(flat, 0), words.count - 1)]
        return VersePosition(surah: w.surah, ayah: w.ayahNumber)
    }

    private var rows: [HistoryRow] {
        (pending.map { [HistoryRow($0, locate: Self.locate)] } ?? []) + model.items.map { HistoryRow($0, locate: Self.locate) }
    }

    var body: some View {
        let text = text, now = Date(), rows = rows
        let days = HistoryDays.group(rows)
        let openable = rows.filter { !$0.isSaving }
        ScrollViewReader { proxy in
            LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                ForEach(days) { day in
                    Section {
                        ForEach(day.rows) { row in
                            card(row, text: text, now: now)
                                .onAppear { if row.id == openable.last?.id { model.loadMore() } }
                        }
                    } header: {
                        header(day.start, text: text, now: now)
                    }
                }
                if model.failed {
                    Text("Could not read your history.").font(.system(size: 13)).foregroundStyle(Theme.textSecondary).padding(16)
                }
            }
            .focusable()
            .focused($focused)
            .focusEffectDisabled()
            .accessibilityElement(children: .contain)
            .onChange(of: focused) { _, now in if now, cursor == nil || !openable.contains(where: { $0.id == cursor }) { cursor = openable.first?.id } }
            .onKeyPress(keys: [.upArrow, .downArrow, .home, .end, .return, .space]) { press in
                guard let i = openable.firstIndex(where: { $0.id == cursor }) ?? (openable.isEmpty ? nil : 0) else { return .ignored }
                switch press.key {
                case .upArrow: cursor = openable[max(i - 1, 0)].id
                case .downArrow: cursor = openable[min(i + 1, openable.count - 1)].id
                case .home: cursor = openable[0].id
                case .end: cursor = openable[openable.count - 1].id
                case .return: onOpen(openable[i].id)
                default: play(openable[i])
                }
                if let c = cursor { proxy.scrollTo(c) }
                return .handled
            }
        }
        .task { model.reload() }
        .onChange(of: pending) { _, now in if now == nil { model.reload() } }  // saved: its row replaces the placeholder
        .onDisappear { player.stop() }
        .onChange(of: MicUse.shared.testBusy) { _, busy in if busy { player.stop() } }
    }

    private func play(_ r: HistoryRow) {
        guard let path = r.record.audioPath, !r.isSaving else { return }
        player.toggle(id: r.id, audioPath: path, in: readingBar)
    }

    private func header(_ day: Date, text: HistoryText, now: Date) -> some View {
        let t = text.dayTitle(day, now: now)
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(t.title).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.textSecondary)
            if let d = t.detail { Text(d).font(.system(size: 12)).foregroundStyle(Theme.textSecondary) }
            Spacer(minLength: 0)
        }
        .padding(.top, 14).padding(.bottom, 8).padding(.horizontal, 2)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.background)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    private func card(_ r: HistoryRow, text: HistoryText, now: Date) -> some View {
        let isCursor = focused && cursor == r.id
        let isPlaying = player.playingID == r.id
        return HStack(spacing: 14) {
            if r.isSaving {
                ProgressView().controlSize(.small).frame(width: 52, height: 52)
            } else {
                ScoreCircle(percent: r.percent).environment(\.locale, text.locale)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(text.name(r)).font(.system(size: 22, weight: .semibold)).foregroundStyle(Theme.text).lineLimit(1).minimumScaleFactor(0.7)
                Text([text.translation(r), text.verses(r)].compactMap { $0 }.joined(separator: " · "))
                    .font(.system(size: 13)).foregroundStyle(Theme.textSecondary).lineLimit(2)
                meta(r, text: text)
            }
            Spacer(minLength: 0)
            if r.hasRecording {
                Button { play(r) } label: {
                    Image(systemName: isPlaying ? "pause.fill" : "play.fill").font(.system(size: 13))
                        .frame(width: 34, height: 34)
                        .foregroundStyle(isPlaying ? Theme.onGold : Theme.goldInk)
                        .background(Circle().fill(isPlaying ? Theme.gold : .clear))
                        .overlay(Circle().strokeBorder(Theme.goldInk, lineWidth: 1.5))
                        .environment(\.layoutDirection, .leftToRight)  // a media glyph points right in every language
                }
                .buttonStyle(.plain).focusable(false).accessibilityHidden(true)
            } else if !r.isSaving {
                Image(systemName: "waveform.slash").font(.system(size: 13)).foregroundStyle(Theme.textTertiary).frame(width: 34, height: 34).accessibilityHidden(true)
            }
            if !r.isSaving { Image(systemName: "chevron.forward").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.textTertiary).accessibilityHidden(true) }
        }
        .padding(.vertical, 12).padding(.horizontal, 14)
        .background(RoundedRectangle(cornerRadius: Theme.cardRadius).fill(hovered == r.id && !r.isSaving ? Theme.raised : Theme.surface))
        .overlay(RoundedRectangle(cornerRadius: Theme.cardRadius).strokeBorder(Theme.goldInk, lineWidth: isCursor ? 2 : 0))
        .padding(.bottom, 8)
        .contentShape(Rectangle())
        .onHover { hovered = $0 ? r.id : (hovered == r.id ? nil : hovered) }
        .onTapGesture { if !r.isSaving { cursor = r.id; onOpen(r.id) } }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(text.label(r, now: now))
        .accessibilityHint(r.isSaving ? "" : text.opensSession)
        .accessibilityAddTraits(r.isSaving ? [] : .isButton)
        .accessibilityAction(named: Text(isPlaying ? text.pauseRecording : text.playRecording)) { play(r) }
        .id(r.id)
    }

    /// One wrapping line (a narrow window breaks it between parts instead of cutting words).
    private func meta(_ r: HistoryRow, text: HistoryText) -> some View {
        var parts: [Text] = [Text(text.time(r.record.date))]
        if r.isSaving {
            parts.append(Text(text.scoring))
        } else {
            parts.append(Text(text.pages(r)))
            parts.append(Text(text.mistakes(r.mistakeCount)).foregroundStyle(r.mistakeCount == 0 ? Theme.good : Theme.bad))
            if let m = text.marked(r.markedCount) { parts.append(Text(m)) }
            if !r.hasRecording { parts.append(Text(text.noRecording)) }
        }
        return parts.dropFirst().reduce(parts[0]) { $0 + Text("  ·  ") + $1 }
            .font(.system(size: 12.5)).foregroundStyle(Theme.textSecondary)
    }
}
