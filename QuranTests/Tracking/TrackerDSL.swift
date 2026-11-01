import XCTest
@testable import Quran

/// Real `quran.sqlite` text, shared because building it is slow. Word numbers are 1-based, as in a mushaf.
enum Q {
    static let database = QuranDatabase()
    static let reference = TrackerReference(database: database)

    private static let ayahIndexByID: [Int: Int] = Dictionary(
        uniqueKeysWithValues: database.ayahs.enumerated().map { ($1.surah * 1000 + $1.ayahNumber, $0) }
    )

    static func flat(_ surah: Int, _ ayah: Int, _ word: Int = 1) -> Int {
        database.flatStart(ofAyahIndex: ayahIndexByID[surah * 1000 + ayah]!) + word - 1
    }

    static func text(_ flat: Int) -> String { reference.words[flat].plain }
    static func alt(_ flat: Int) -> String { reference.words[flat].alt }
    static func texts(_ flats: Range<Int>) -> [String] { flats.map(text) }
    static func ayahStart(ofFlat flat: Int) -> Int { database.flatStart(ofAyahIndex: reference.words[flat].ayahIndex) }
    static var lastFlat: Int { reference.words.count - 1 }

    // MARK: Uniqueness, computed here so it doesn't depend on the code under test

    /// Letters only; seats, ى and ٱ kept.
    private static let fine = reference.words.map { letters($0.plain, coarse: false) }
    /// Letters only, every hamza one letter, ا/ى/ي one letter. Far coarser than the spec's normalisation.
    private static let coarse = reference.words.map { letters($0.plain, coarse: true) }

    private static func letters(_ word: String, coarse: Bool) -> [UInt32] {
        var out: [UInt32] = []
        for value in word.unicodeScalars.map(\.value) {
            switch value {
            case 0x064B...0x0652, 0x0640, 0x06D6...0x06ED: continue
            case 0x0670, 0x0671: out.append(0x0627)
            case 0x0622 where coarse: out += [0x0621, 0x0627]
            case 0x0623, 0x0624, 0x0625, 0x0626: out.append(coarse ? 0x0621 : value)
            case 0x0649, 0x064A: out.append(coarse ? 0x0627 : value)
            default: out.append(value)
            }
        }
        return out
    }

    private static func hits(_ corpus: [[UInt32]], _ flat: Int, _ count: Int) -> Int {
        let run = Array(corpus[flat..<(flat + count)])
        var total = 0
        for start in 0...(corpus.count - count) where corpus[start] == run[0] {
            if Array(corpus[start..<(start + count)]) == run { total += 1 }
        }
        return total
    }

    /// How many places the words `flat..<flat+count` occur, under the coarse fold.
    static func occurrences(from flat: Int, count: Int) -> Int { hits(coarse, flat, count) }

    /// Smallest k >= `minWords` whose run from `flat` is unique. Nil if the fold changes the answer: then the lock
    /// point would depend on normalisation details and the passage is no use as a fixture.
    static func lockLength(from flat: Int, minWords: Int = 3) -> Int? {
        func first(_ corpus: [[UInt32]]) -> Int? {
            (minWords...40).first { hits(corpus, flat, $0) == 1 }
        }
        guard let k = first(coarse), first(fine) == k else { return nil }
        return k
    }
}

/// One decode block: ASR word times are decode positions quantised to 300 ms.
let blockSamples: Sample = 4800
/// `stopTolMs` + `minSilenceMs` at defaults.
let stopDeadlineSamples: Sample = 4000

struct Window: Equatable {
    var id: Int
    var start: Sample
}

enum TrackerEvent {
    /// `window` switches the current window (a handover) and stays in force for later events.
    case asr(final: [ASRWord] = [], tentative: [ASRWord] = [], window: Window? = nil)
    case silence(Sample, Sample?)
    case clock(Sample)
    case end
}

/// Drives one tracker. Every event states status, cursor, mistakes and attempts; `on` checks them plus the invariants
/// that hold after any event (no lookahead, committed layer append-only, red only on the cursor, stats match the log).
final class TrackerScript {
    let config: TrackerConfig
    private(set) var tracker: RecitationTracker
    private(set) var snap: TrackerSnapshot
    private var previous: TrackerSnapshot?
    private(set) var window = Window(id: 0, start: 0)
    private var log: [(ASRUpdateOrOther, TrackerSnapshot)] = []
    private var expectedAttempts: [Attempt] = []
    private var expectedBound: Int?
    private(set) var expectedCursor = 0

    /// Next free decode block, for tests that need fresh times.
    var block = 1

    private enum ASRUpdateOrOther {
        case asr(ASRUpdate), silence(SilenceEvent), clock(Sample), end
    }

    init(config: TrackerConfig = TrackerConfig()) {
        self.config = config
        tracker = RecitationTracker(reference: Q.reference, config: config)
        snap = tracker.snapshot
    }

    /// Applies an event with no assertions. For tests that compare two runs.
    func apply(_ event: TrackerEvent) {
        previous = snap
        let resolved: ASRUpdateOrOther
        switch event {
        case let .asr(final, tentative, newWindow):
            if let newWindow { window = newWindow }
            resolved = .asr(ASRUpdate(windowID: window.id, windowStart: window.start, final: final, tentative: tentative))
        case let .silence(start, end):
            resolved = .silence(SilenceEvent(start: start, end: end))
        case let .clock(now):
            resolved = .clock(now)
        case .end:
            resolved = .end
        }
        Self.feed(resolved, to: &tracker)
        snap = tracker.snapshot
        log.append((resolved, snap))
    }

    private static func feed(_ event: ASRUpdateOrOther, to tracker: inout RecitationTracker) {
        switch event {
        case let .asr(update): tracker.asr(update)
        case let .silence(silence): tracker.silence(silence)
        case let .clock(now): tracker.clock(now)
        case .end: tracker.end()
        }
    }

    /// `cursor`: nil means this test doesn't pin the cursor at this event (only where the spec leaves it open).
    /// `attempts`: the attempts this event adds to the committed log; the whole log is compared.
    /// `status`: flats to check exactly; other flats above the cursor must be hidden.
    func on(_ event: TrackerEvent, cursor: Int?, mistakes: Set<Int>, attempts: [Attempt], status: [Int: WordStatus],
            committedCursor: Int? = nil, endSample: Sample? = nil, revealed: Set<Int>? = nil,
            phase: TrackerPhase = .tracking, file: StaticString = #filePath, line: UInt = #line) {
        apply(event)
        expectedAttempts += attempts
        if let cursor { expectedCursor = cursor }

        XCTAssertEqual(snap.phase, phase, "phase", file: file, line: line)
        if let cursor { XCTAssertEqual(snap.cursor, cursor, "cursor", file: file, line: line) }
        XCTAssertEqual(snap.committed.mistakeWords, mistakes, "committed mistakes", file: file, line: line)
        XCTAssertEqual(snap.committed.attempts, expectedAttempts, "committed attempts", file: file, line: line)
        for (flat, want) in status.sorted(by: { $0.key < $1.key }) {
            XCTAssertEqual(snap.status(of: flat), want, "status of flat \(flat) «\(Q.text(flat))»", file: file, line: line)
        }
        if let committedCursor { XCTAssertEqual(snap.committed.cursor, committedCursor, "committed cursor", file: file, line: line) }
        if let endSample { XCTAssertEqual(snap.committed.endSample, endSample, "committed endSample", file: file, line: line) }
        if let revealed { XCTAssertEqual(snap.committed.revealed, revealed, "committed revealed", file: file, line: line) }
        if let expectedBound { XCTAssertEqual(snap.bound, expectedBound, "bound moved", file: file, line: line) }
        checkInvariants(explicit: status, file: file, line: line)
    }

    /// Still locating: no location, nothing committed, the given flats hidden.
    func onLocating(_ event: TrackerEvent, hidden: [Int] = [], file: StaticString = #filePath, line: UInt = #line) {
        apply(event)
        XCTAssertEqual(snap.phase, .locating, "phase", file: file, line: line)
        XCTAssertNil(snap.bound, "bound while locating", file: file, line: line)
        XCTAssertNil(snap.cursor, "cursor while locating", file: file, line: line)
        XCTAssertEqual(snap.committed, CommittedState(), "committed while locating", file: file, line: line)
        for flat in hidden {
            XCTAssertEqual(snap.status(of: flat), .hidden, "flat \(flat) while locating", file: file, line: line)
        }
    }

    private func checkInvariants(explicit: [Int: WordStatus], file: StaticString, line: UInt) {
        let committed = snap.committed
        if snap.phase != .locating {
            let clean = committed.revealed.subtracting(committed.mistakeWords).count
            let attempted = committed.revealed.union(committed.mistakeWords).count
            XCTAssertEqual(snap.accuracy, attempted == 0 ? 0 : Double(clean) / Double(attempted), accuracy: 1e-9, "accuracy", file: file, line: line)
            XCTAssertEqual(snap.mistakeCount, committed.mistakeWords.count, "mistakeCount", file: file, line: line)
        }
        if let before = previous?.committed, previous?.phase != .locating {
            XCTAssertGreaterThanOrEqual(committed.cursor, before.cursor, "committed cursor went back", file: file, line: line)
            XCTAssertGreaterThanOrEqual(committed.endSample, before.endSample, "committed endSample went back", file: file, line: line)
            XCTAssertTrue(committed.mistakeWords.isSuperset(of: before.mistakeWords), "committed mistake vanished", file: file, line: line)
            XCTAssertTrue(committed.revealed.isSuperset(of: before.revealed), "revealed word un-revealed", file: file, line: line)
            XCTAssertEqual(Array(committed.attempts.prefix(before.attempts.count)), before.attempts, "attempt log rewritten", file: file, line: line)
        }
        guard let bound = snap.bound else { return }
        expectedBound = expectedBound ?? bound
        XCTAssertEqual(committed.bound, bound, "committed bound", file: file, line: line)
        XCTAssertTrue(committed.revealed.allSatisfy { $0 >= bound }, "revealed before the bound", file: file, line: line)
        XCTAssertTrue(committed.mistakeWords.allSatisfy { $0 >= bound }, "mistake before the bound", file: file, line: line)

        if snap.phase == .finished {
            let inside = max(0, bound - 2)...min(Q.lastFlat, (snap.cursor ?? committed.cursor) + 5)
            for flat in Array(inside) + [0, Q.lastFlat] {
                let status = snap.status(of: flat)
                XCTAssertFalse([WordStatus.hidden, .pending, .mistakeLive, .mistakeCommitted].contains(status), "flat \(flat) is \(status) after end", file: file, line: line)
            }
            return
        }
        guard snap.phase == .tracking, let cursor = snap.cursor else { return }

        XCTAssertGreaterThanOrEqual(cursor, bound, "cursor before the bound", file: file, line: line)
        XCTAssertLessThanOrEqual(committed.cursor, cursor, "committed cursor ahead of the live one", file: file, line: line)
        if bound > 0 { XCTAssertEqual(snap.status(of: bound - 1), .shown, "word before the bound", file: file, line: line) }

        for flat in bound...min(Q.lastFlat, cursor + 5) {
            let status = snap.status(of: flat)
            if flat > cursor, explicit[flat] == nil {
                XCTAssertEqual(status, .hidden, "lookahead: flat \(flat) above cursor \(cursor)", file: file, line: line)
            }
            if status == .mistakeLive || status == .pending {
                XCTAssertEqual(flat, cursor, "\(status) away from the cursor", file: file, line: line)
            }
            if status == .mistakeCommitted {
                XCTAssertTrue(committed.mistakeWords.contains(flat), "mistakeCommitted without a committed mistake at \(flat)", file: file, line: line)
            }
            if status == .correct {
                XCTAssertFalse(committed.mistakeWords.contains(flat), "clean status on a committed mistake at \(flat)", file: file, line: line)
            }
            if committed.revealed.contains(flat) {
                XCTAssertEqual(status, committed.mistakeWords.contains(flat) ? .correctAfterMistake : .correct, "revealed flat \(flat)", file: file, line: line)
            }
        }
    }

    /// The same events, replayed on a fresh tracker, give the same snapshot at every step.
    func assertDeterministic(file: StaticString = #filePath, line: UInt = #line) {
        var fresh = RecitationTracker(reference: Q.reference, config: config)
        for (index, entry) in log.enumerated() {
            Self.feed(entry.0, to: &fresh)
            XCTAssertEqual(fresh.snapshot, entry.1, "snapshot differs at event \(index)", file: file, line: line)
        }
    }

    // MARK: Setup steps, asserted like any other event

    /// Feeds the first words from `flat` with finals, one per update, until they are unique in the Quran, asserting
    /// locating before and locked after. Returns the number of words fed.
    @discardableResult
    func lock(at flat: Int, file: StaticString = #filePath, line: UInt = #line) -> Int {
        guard let count = Q.lockLength(from: flat, minWords: config.lockMinWords) else {
            XCTFail("no fold-independent lock point from flat \(flat)", file: file, line: line)
            return 0
        }
        XCTAssertEqual(Q.occurrences(from: flat, count: count), 1, "lock-in passage not unique", file: file, line: line)
        for index in 0..<(count - 1) {
            onLocating(.asr(final: [word(Q.text(flat + index), block + index)]), hidden: [flat], file: file, line: line)
        }
        let bound = Q.ayahStart(ofFlat: flat)
        var status = Dictionary(uniqueKeysWithValues: (flat..<(flat + count)).map { ($0, WordStatus.correct) })
        status[flat + count] = .hidden
        for head in bound..<flat { status[head] = .shown }
        on(.asr(final: [word(Q.text(flat + count - 1), block + count - 1)]), cursor: flat + count, mistakes: [], attempts: [], status: status, file: file, line: line)
        XCTAssertEqual(snap.bound, bound, "bound = start of the ayah", file: file, line: line)
        expectedBound = bound
        block += count
        return count
    }

    /// Recites correct finals from the cursor up to, not including, `flat`.
    func recite(to flat: Int, file: StaticString = #filePath, line: UInt = #line) {
        guard flat > expectedCursor else { return }
        let from = expectedCursor
        let words = (from..<flat).map { word(Q.text($0), block + $0 - from) }
        on(.asr(final: words), cursor: flat, mistakes: [], attempts: [], status: [flat - 1: .correct, flat: .hidden], file: file, line: line)
        block += flat - from
    }

    /// Passes the stop deadline and sends an empty update, so a held-back final is promoted and the tail is empty.
    func settle(mistakes: Set<Int> = [], file: StaticString = #filePath, line: UInt = #line) {
        let cursor = expectedCursor
        on(.clock((block + 1) * blockSamples), cursor: cursor, mistakes: mistakes, attempts: [], status: [:], file: file, line: line)
        on(.asr(), cursor: cursor, mistakes: mistakes, attempts: [], status: [:], committedCursor: cursor, file: file, line: line)
        block += 3
    }
}

/// Word with start at `block` and end at `to` (default the same block: a word decoded in one block).
func word(_ text: String, _ block: Int, to endBlock: Int? = nil, p: Float = 0.99) -> ASRWord {
    ASRWord(text: text, start: block * blockSamples, end: (endBlock ?? block) * blockSamples, confidence: p)
}

class TrackerTestCase: XCTestCase {
    /// Reference word `flat`, as text, heard at `block`.
    func r(_ flat: Int, _ block: Int, to endBlock: Int? = nil, p: Float = 0.99) -> ASRWord {
        word(Q.text(flat), block, to: endBlock, p: p)
    }

    func attempt(_ flat: Int, _ heard: ASRWord) -> Attempt {
        Attempt(flat: flat, heard: heard.text, start: heard.start, end: heard.end)
    }

    /// A closed silence starting 50 ms after the block, so it ends before any word decoded `ms / 300 + 1` blocks later.
    func silence(after block: Int, ms: Int) -> TrackerEvent {
        let start = block * blockSamples + 800
        return .silence(start, start + ms * 16)
    }

    /// Locks at `start`, recites correctly to `cursorAt`, and settles: committed cursor = cursor, empty tail.
    func session(lockAt start: Int, cursorAt: Int? = nil, config: TrackerConfig = TrackerConfig(),
                 file: StaticString = #filePath, line: UInt = #line) -> TrackerScript {
        let script = TrackerScript(config: config)
        script.lock(at: start, file: file, line: line)
        if let cursorAt { script.recite(to: cursorAt, file: file, line: line) }
        script.settle(file: file, line: line)
        return script
    }
}

/// The facts the tracker tests rely on. Green under the stubs by design: they check the data, not the tracker.
final class TrackerDataTests: XCTestCase {
    func testSpecExamplesAreTheRealText() {
        XCTAssertEqual(Q.texts(Q.flat(32, 4, 1)..<Q.flat(32, 4, 4)), ["اللَّهُ", "الَّذِي", "خَلَقَ"])
        XCTAssertEqual(Q.text(Q.flat(32, 4, 4)), "السَّمَاوَاتِ")
        XCTAssertEqual(Q.text(Q.flat(1, 3, 2)), "الرَّحِيمِ")
        XCTAssertEqual(Q.text(Q.flat(1, 4, 1)), "مَالِكِ")
        XCTAssertEqual(Q.flat(32, 4, 1) - 1, Q.flat(32, 3, 18), "32:3 has 18 words, so its last is just before 32:4")
    }

    func testTwinsAreTwins() {
        XCTAssertEqual(Q.texts(Q.flat(1, 1, 3)..<Q.flat(1, 1, 5)), Q.texts(Q.flat(1, 3, 1)..<Q.flat(1, 3, 3)))
        XCTAssertEqual(Q.texts(Q.flat(55, 13)..<Q.flat(55, 14)), Q.texts(Q.flat(55, 16)..<Q.flat(55, 17)))
        XCTAssertEqual(Q.flat(55, 14) - Q.flat(55, 13), 4)
        XCTAssertEqual(Q.flat(41, 46) - Q.flat(41, 45), 18)
        XCTAssertEqual(Q.flat(11, 111) - Q.flat(11, 110), 18)
        XCTAssertEqual(Q.occurrences(from: Q.flat(41, 45), count: 18), 2, "41:45 = 11:110")
    }

    /// Plain and assimilated spellings differ only in marks.
    func testAltDiffersFromPlainInMarksOnly() {
        XCTAssertEqual(Q.text(Q.flat(32, 2, 7)), "رَبِّ")
        XCTAssertEqual(Q.alt(Q.flat(32, 2, 7)), "رَّبِّ")
    }

    func testLockLengthsAreIndependentOfTheFold() {
        let expected = [(Q.flat(32, 2), 3), (Q.flat(32, 3), 4), (Q.flat(32, 3, 5), 4), (Q.flat(32, 4), 6), (Q.flat(32, 5), 3),
                        (Q.flat(1, 2), 5), (Q.flat(1, 3), 3), (Q.flat(55, 12), 3), (Q.flat(55, 13), 5),
                        (Q.flat(41, 45), 19), (Q.flat(11, 110), 19), (Q.flat(89, 21), 3), (Q.flat(112, 1), 3)]
        for (flat, count) in expected {
            XCTAssertEqual(Q.lockLength(from: flat), count, "«\(Q.text(flat))» flat \(flat)")
        }
        XCTAssertEqual(Q.lockLength(from: Q.flat(32, 5, 2)), 3, "الأمر من السماء, for the fragment-in-buffer test")
    }
}
