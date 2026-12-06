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
        // Verse 32:1 is one word, so the recited times before 32:2's second word are 1 and 11: fewer than 3, from the first.
        XCTAssertEqual(plan.start(of: flat(32, 2, 2)) ?? -1, 1 - PlaybackPlan.lead, accuracy: 0.001)
        XCTAssertEqual(plan.start(of: flat(32, 3, 3)) ?? -1, 11 - PlaybackPlan.lead, accuracy: 0.001)   // 3 back from 23 (22 skipped): 21, 13, 11
        XCTAssertEqual(plan.start(of: flat(32, 1, 1)) ?? -1, 1 - PlaybackPlan.lead, accuracy: 0.001)    // none earlier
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

    func testHearItReportsPlaybackFailureForATimedWord() {
        let (p, clip, _) = make()
        clip.playResult = false
        XCTAssertEqual(p.hear(flat: flat(32, 2, 2)), .unplayable)
        XCTAssertFalse(p.isPlaying)
    }

    func testHearItStartsBeforeWordAndStopsAfterIt() {
        let (p, clip, _) = make()
        XCTAssertEqual(p.hear(flat: flat(32, 2, 2)), .playing)
        XCTAssertEqual(clip.currentTime, (1 - PlaybackPlan.lead), accuracy: 0.001)
        XCTAssertTrue(p.isPlaying)
        clip.currentTime = 13.0; p.tick()                       // next word starts at 13: still within its grace
        XCTAssertTrue(p.isPlaying)
        clip.currentTime = 13.4; p.tick()
        XCTAssertFalse(p.isPlaying)
        XCTAssertEqual(p.hear(flat: flat(32, 9, 9)), .unplayable)             // no time: nothing plays
    }

    func testPreviousAndNextMistake() {
        let (p, clip, _) = make()
        XCTAssertTrue(p.hasNext); XCTAssertFalse(p.hasPrevious)
        p.next()
        XCTAssertEqual(clip.currentTime, (1 - PlaybackPlan.lead), accuracy: 0.001)
        XCTAssertTrue(p.isPlaying)
        XCTAssertFalse(p.hasNext)
        p.seek(to: 30)
        XCTAssertTrue(p.hasPrevious)
        p.previous()
        XCTAssertEqual(clip.currentTime, (1 - PlaybackPlan.lead), accuracy: 0.001)
        p.close()
    }

    func testNextReachesLastMistakeAfterScrubbingIntoItsLeadIn() {
        let (p, clip, plan) = make()
        clip.playResult = false
        p.seek(to: 11.99)
        XCTAssertEqual(plan.nextMistake(after: p.position), plan.start(of: flat(32, 2, 2)))
        XCTAssertTrue(p.hasNext)
        p.next()
        XCTAssertEqual(p.position, 1 - PlaybackPlan.lead)
        XCTAssertFalse(p.hasNext)

        p.seek(to: p.position)
        XCTAssertTrue(p.hasNext)
        p.seek(to: 12)
        XCTAssertFalse(p.hasNext)
    }

    func testRepeatedNextAdvancesThroughOverlappingLeadIns() {
        var r = record()
        r.words = (0..<7).map { WordResult(flat: 100 + $0, outcome: .correct, audioOffset: Double($0 + 1)) }
        r.mistakes = [103, 104, 105].map {
            MistakeRecord(flat: $0, expected: "x", heard: nil, type: .wrong, audioOffset: nil)
        }
        let plan = PlaybackPlan(record: r, database: db)
        let clip = Clip(), p = SessionPlayer(plan: plan, clip: clip)
        clip.playResult = false
        clip.currentTime = 2
        p.tick()

        for flat in [103, 104, 105] {
            XCTAssertTrue(p.hasNext)
            p.next()
            XCTAssertEqual(p.position, plan.start(of: flat))
            clip.currentTime += 0.15
            p.tick()
        }
        XCTAssertFalse(p.hasNext)

        p.previous()
        XCTAssertEqual(p.position, plan.start(of: 104))
        p.next()
        XCTAssertEqual(p.position, plan.start(of: 105))
    }

    func testNextSkipsSharedStartsAndKeepsItsPlaceAfterMarkingCorrect() {
        var r = record()
        let skipped = [103, 104, 105]
        let later = 108
        r.words = [1.0, 2, 3, 4, 4, 4, 4, 5, 6].enumerated().map { index, time in
            let flat = 100 + index
            return WordResult(flat: flat, outcome: skipped.contains(flat) || flat == later ? .mistake : .correct, audioOffset: time)
        }
        r.mistakes = skipped.map { MistakeRecord(flat: $0, expected: "x", heard: nil, type: .skipped, audioOffset: 4) }
        r.mistakes.append(MistakeRecord(flat: later, expected: "x", heard: nil, type: .wrong, audioOffset: 6))
        let plan = PlaybackPlan(record: r, database: db)
        let clip = Clip(), p = SessionPlayer(plan: plan, clip: clip)
        clip.playResult = false

        p.next()
        XCTAssertEqual(p.position, 1 - PlaybackPlan.lead)
        p.next()
        XCTAssertEqual(p.position, 3 - PlaybackPlan.lead)

        r.words[8].markedCorrect = true
        p.plan = PlaybackPlan(record: r, database: db)
        XCTAssertFalse(p.hasNext)
        p.next()
        XCTAssertEqual(p.position, 3 - PlaybackPlan.lead)
    }

    /// Skipped and hint-shown words do not count as recited, words stamped together count once, untimed words are ignored.
    func testLeadInCountsOnlyRecitedTimes() {
        var r = record()
        let times: [Double?] = [2, 4, 6, 7, 10, 10, nil, 12, 12]
        r.words = times.enumerated().map { WordResult(flat: 100 + $0, outcome: .correct, audioOffset: $1) }
        r.mistakes = [(103, MistakeType.revealed, 7.0), (107, .skipped, 12), (108, .wrong, 12)].map {
            MistakeRecord(flat: $0.0, expected: "x", heard: nil, type: $0.1, audioOffset: $0.2)
        }
        let plan = PlaybackPlan(record: r, database: db)
        XCTAssertEqual(plan.start(of: 107), 4 - PlaybackPlan.lead)      // 10, 6, 4
        XCTAssertEqual(plan.start(of: 108), 4 - PlaybackPlan.lead)
        XCTAssertEqual(plan.start(of: 101), 2 - PlaybackPlan.lead)
        XCTAssertNil(plan.start(of: 106))
        XCTAssertEqual(plan.stop(after: 104), 12.3)                     // past the word stamped with it
        XCTAssertNil(plan.stop(after: 107))
    }

    func testPreviousDoesNotStepOverCloseMistakes() {
        var r = record()
        r.words = (0..<10).map { WordResult(flat: 100 + $0, outcome: .correct, audioOffset: Double($0) * 0.6 + 1) }
        r.mistakes = [103, 108, 109].map { MistakeRecord(flat: $0, expected: "x", heard: nil, type: .wrong, audioOffset: Double($0 - 100) * 0.6 + 1) }
        let plan = PlaybackPlan(record: r, database: db)
        let a = plan.start(of: 103)!, b = plan.start(of: 108)!, c = plan.start(of: 109)!
        XCTAssertEqual(plan.previousMistake(before: c), b)
        XCTAssertEqual(plan.previousMistake(before: b), a)
        XCTAssertEqual(plan.previousMistake(before: c + 1.5), c)
        XCTAssertNil(plan.previousMistake(before: a))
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
