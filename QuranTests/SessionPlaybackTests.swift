import XCTest
@testable import Quran

/// Playback (#38): the plan (ticks, labels, jumps) on real verse positions, and the player against a fake clip (no sound).
@MainActor
final class SessionPlaybackTests: XCTestCase {
    static let db = QuranDatabase()
    var db: QuranDatabase { Self.db }

    private func flat(_ surah: Int, _ ayah: Int, _ n: Int) -> Int {
        db.flatStart(ofAyahIndex: db.ayahs.firstIndex { $0.surah == surah && $0.ayahNumber == ayah }!) + n - 1
    }

    /// Words 1-3 of verses 1, 2 and 3 at 10 s steps; the second word of verses 2 and 3 are mistakes, the one in verse 3 marked correct.
    private func record(audio: String? = "a.m4a") -> SessionRecord {
        var words: [WordResult] = [], mistakes: [MistakeRecord] = []
        for (i, v) in [1, 2, 3].enumerated() {
            for n in 1...3 {
                let f = flat(32, v, n), t = Double(i * 10 + n)
                let bad = n == 2 && v > 1
                words.append(WordResult(flat: f, outcome: bad ? .mistake : .correct, markedCorrect: bad && v == 3, audioOffset: t))
                if bad { mistakes.append(MistakeRecord(flat: f, expected: "x", heard: nil, type: .skipped, audioOffset: t)) }
            }
        }
        return SessionRecord(id: 1, date: Date(), firstFlat: flat(32, 1, 1), lastFlat: flat(32, 3, 3), firstPage: 415, lastPage: 415, accuracy: 0.8,
                             durationSeconds: 40, audioPath: audio, words: words, mistakes: mistakes)
    }

    final class Clip: ClipPlaying {
        var currentTime = 0.0, duration = 40.0, rate: Float = 1
        var playing = false, playResult = true
        func play() -> Bool { playing = playResult; return playResult }
        func pause() { playing = false }
        func stop() { playing = false; currentTime = 0 }
    }

    private func make() -> (SessionPlayer, Clip, PlaybackPlan) {
        let plan = PlaybackPlan(record: record(), database: db), clip = Clip()
        return (SessionPlayer(plan: plan, clip: clip), clip, plan)
    }

    func testTicksSkipMarkedCorrectAndVerseLabelsFollowVerses() {
        let plan = PlaybackPlan(record: record(), database: db)
        XCTAssertEqual(plan.ticks.map(\.time), [12])            // verse 3's mistake is marked correct: no tick
        XCTAssertEqual(plan.verses.map(\.ayah), [1, 2, 3])
        XCTAssertEqual(plan.verses.map(\.time), [1, 11, 21])
        XCTAssertEqual(plan.labels(duration: 40).map(\.ayah), [1, 2, 3])   // 25% apart
        XCTAssertEqual(plan.labels(duration: 400).map(\.ayah), [1])        // too close at this width: only the first
        XCTAssertEqual(plan.labels(duration: 0).count, 0)
    }

    func testWordAtTimeAndStartOfWord() {
        let plan = PlaybackPlan(record: record(), database: db)
        XCTAssertNil(plan.flat(at: 0.5))
        XCTAssertEqual(plan.flat(at: 12.5), flat(32, 2, 2))
        XCTAssertEqual(plan.start(of: flat(32, 2, 2)) ?? -1, 12 - PlaybackPlan.lead, accuracy: 0.001)
        XCTAssertEqual(plan.start(of: flat(32, 1, 1)) ?? -1, 1 - PlaybackPlan.lead, accuracy: 0.001)
        XCTAssertLessThanOrEqual(PlaybackPlan.lead, 0.3)
        XCTAssertNil(plan.start(of: flat(32, 9, 9)))
    }

    func testPlayPauseAndTickMovesTheWord() {
        let (p, clip, _) = make()
        p.toggle()
        XCTAssertTrue(p.isPlaying); XCTAssertTrue(clip.playing)
        clip.currentTime = 12.4; p.tick()
        XCTAssertEqual(p.playingFlat, flat(32, 2, 2)); XCTAssertEqual(p.position, 12.4, accuracy: 0.001)
        p.toggle()
        XCTAssertFalse(p.isPlaying); XCTAssertFalse(clip.playing)
        p.close()
    }

    func testPlayFailureStaysPaused() {
        let (p, clip, _) = make()
        clip.playResult = false
        p.toggle()
        XCTAssertFalse(p.isPlaying)
    }

    func testHearItStartsBeforeWordAndStopsAfterIt() {
        let (p, clip, _) = make()
        XCTAssertTrue(p.hear(flat: flat(32, 2, 2)))
        XCTAssertEqual(clip.currentTime, (12 - PlaybackPlan.lead), accuracy: 0.001)
        XCTAssertTrue(p.isPlaying)
        clip.currentTime = 13.0; p.tick()                       // next word starts at 13: still within its grace
        XCTAssertTrue(p.isPlaying)
        clip.currentTime = 13.4; p.tick()
        XCTAssertFalse(p.isPlaying)
        XCTAssertFalse(p.hear(flat: flat(32, 9, 9)))             // no time: nothing plays
    }

    func testPreviousAndNextMistake() {
        let (p, clip, _) = make()
        XCTAssertTrue(p.hasNext); XCTAssertFalse(p.hasPrevious)
        p.next()
        XCTAssertEqual(clip.currentTime, (12 - PlaybackPlan.lead), accuracy: 0.001)
        XCTAssertTrue(p.isPlaying)
        XCTAssertFalse(p.hasNext)
        p.seek(to: 30)
        XCTAssertTrue(p.hasPrevious)
        p.previous()
        XCTAssertEqual(clip.currentTime, (12 - PlaybackPlan.lead), accuracy: 0.001)
        p.close()
    }

    func testSpeedCyclesAndSeekClamps() {
        let (p, clip, _) = make()
        XCTAssertEqual(p.speed, 1)
        p.cycleSpeed(); XCTAssertEqual(p.speed, 1.25); XCTAssertEqual(clip.rate, 1.25)
        p.cycleSpeed(); p.cycleSpeed(); XCTAssertEqual(p.speed, 0.75)
        p.seek(to: 999); XCTAssertEqual(p.position, 40)
        p.seek(to: -5); XCTAssertEqual(p.position, 0)
    }

    func testMissingFileOpensNothing() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pb-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let plan = PlaybackPlan(record: record(), database: db)
        XCTAssertNil(SessionPlayer.open(audioPath: "gone.m4a", plan: plan, folder: dir))
        XCTAssertNil(SessionPlayer.open(audioPath: "../x.m4a", plan: plan, folder: dir))
        XCTAssertNil(SessionPlayer.open(audioPath: "a.m4a", plan: plan, folder: nil))
        try Data("not audio".utf8).write(to: dir.appendingPathComponent("bad.m4a"))
        XCTAssertNil(SessionPlayer.open(audioPath: "bad.m4a", plan: plan, folder: dir))
    }
}
