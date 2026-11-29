#if DEBUG
import Foundation

/// Sessions in order get ids 1...: 1 = 36:1-12 (4 mistakes), 2 = no mistakes, 3 = no recording (9 mistakes), 8 = long list (22). Open one with QURAN_OVERLAY=session:N.
/// QURAN_HISTORY_FIXTURE=normal|long|empty: an in-memory History full of made-up sessions, for review screenshots. Never touches the real store.
enum HistoryFixtures {
    /// QURAN_HISTORY_SAVING=1: a placeholder row as if a session had just stopped.
    static func pending(environment: [String: String] = ProcessInfo.processInfo.environment) -> PendingSession? {
        guard environment["QURAN_HISTORY_SAVING"] != nil else { return nil }
        let w = RecitationResources.database().flatWords
        guard let a = w.firstIndex(where: { $0.surah == 67 && $0.ayahNumber == 1 }), let b = w.lastIndex(where: { $0.surah == 67 && $0.ayahNumber == 12 }) else { return nil }
        return PendingSession(date: Date(), firstFlat: a, lastFlat: b)
    }

    static func store(environment: [String: String] = ProcessInfo.processInfo.environment) -> SessionStore? {
        guard let kind = environment["QURAN_HISTORY_FIXTURE"], let store = try? SessionStore(path: ":memory:") else { return nil }
        let db = RecitationResources.database()
        func flat(_ surah: Int, _ ayah: Int, last: Bool) -> Int {
            let i = last ? db.flatWords.lastIndex { $0.surah == surah && $0.ayahNumber == ayah } : db.flatWords.firstIndex { $0.surah == surah && $0.ayahNumber == ayah }
            return i ?? 0
        }
        let now = Date(), cal = Calendar.current
        func add(day: Int, hour: Int, minute: Int, _ s1: Int, _ a1: Int, _ s2: Int, _ a2: Int, acc: Double, mistakes: Int, recording: Bool, marked: Int = 0) {
            let date = cal.date(bySettingHour: hour, minute: minute, second: 0, of: cal.date(byAdding: .day, value: -day, to: now)!)!
            let f1 = flat(s1, a1, last: false), f2 = flat(s2, a2, last: true)
            let p1 = db.ayahs[db.flatWords[f1].ayahIndex].startPage, p2 = db.ayahs[db.flatWords[f2].ayahIndex].endPage
            let red = Array(Set((0..<mistakes).map { f1 + (f2 - f1) * ($0 + 1) / (mistakes + 1) })).sorted()
            // Each kind of mistake in turn: another mushaf word heard, nothing heard, the same letters with other vowels,
            // and a word from far away (heard, but not near this one).
            func strip(_ x: String) -> String { String(String.UnicodeScalarView(x.unicodeScalars.filter { !(0x064B...0x065F).contains($0.value) && $0.value != 0x0670 && !(0x06D6...0x06ED).contains($0.value) })) }
            // With a recording the words are timed across the 60 s of the fixture clip (QURAN_FIXTURE_AUDIO_DIR).
            func at(_ n: Int) -> Double? { recording ? 3 + 55 * (Double(n) + 0.5) / Double(max(red.count, 1)) : nil }
            let records = red.enumerated().map { n, f -> MistakeRecord in
                let w = db.flatWords[f].rawWord
                switch n % 4 {
                case 0: return MistakeRecord(flat: f, expected: w, heard: db.flatWords[min(f + 1, db.flatWords.count - 1)].rawWord, type: .wrong, audioOffset: at(n))
                case 1: return MistakeRecord(flat: f, expected: w, heard: nil, type: .skipped, audioOffset: at(n))
                case 2: return MistakeRecord(flat: f, expected: w, heard: strip(w), type: .wrong, audioOffset: at(n))
                default: return MistakeRecord(flat: f, expected: w, heard: db.flatWords[(f + 500) % db.flatWords.count].rawWord, type: .wrong, audioOffset: at(n))
                }
            }
            _ = try? store.save(SessionRecord(date: date, firstFlat: f1, lastFlat: f2, firstPage: p1, lastPage: p2, accuracy: acc, durationSeconds: 60,
                                              audioPath: recording ? "fixture.m4a" : nil,
                                              words: red.enumerated().map { WordResult(flat: $1, outcome: .mistake, markedCorrect: $0 % 5 == 1 && $0 / 5 < marked, audioOffset: at($0)) },
                                              mistakes: records))
        }
        if kind == "empty" { return store }  // a new user: no sessions
        add(day: 0, hour: 18, minute: 5, 36, 1, 36, 12, acc: 0.88, mistakes: 4, recording: true)
        add(day: 0, hour: 8, minute: 12, 1, 1, 2, 5, acc: 1, mistakes: 0, recording: true)
        add(day: 1, hour: 21, minute: 30, 18, 1, 18, 10, acc: 0.72, mistakes: 9, recording: false)
        add(day: 1, hour: 13, minute: 2, 55, 1, 55, 13, acc: 0.91, mistakes: 3, recording: true)
        add(day: 4, hour: 7, minute: 45, 78, 1, 78, 16, acc: 0.85, mistakes: 5, recording: true)
        add(day: 12, hour: 20, minute: 10, 67, 1, 67, 30, acc: 0.96, mistakes: 2, recording: true)
        add(day: 400, hour: 19, minute: 0, 1, 1, 1, 7, acc: 0.64, mistakes: 6, recording: false)
        add(day: 2, hour: 9, minute: 0, 2, 1, 2, 40, acc: 0.74, mistakes: 22, recording: true, marked: 2)  // session 8: a long list across pages
        if kind == "long" {
            let surahs = [67, 36, 18, 55, 78, 112, 109, 103]
            for i in 0..<90 { let s = surahs[i % surahs.count]; add(day: 13 + i / 2, hour: 20 - (i % 2) * 6, minute: (i * 7) % 60, s, 1, s, s == 112 ? 4 : 5, acc: 0.6 + Double((i * 13) % 40) / 100, mistakes: (i * 5) % 10, recording: i % 5 != 0) }
        }
        return store
    }
}
#endif
