import Foundation
import Testing
@testable import Quran

/// The save wiring of #29, headless: no microphone, no window, an in-memory store and no recording folder.
@MainActor
struct SessionSavingTests {
    private final class Box: @unchecked Sendable {
        let store: SessionStore
        var saves = 0
        init() throws { store = try SessionStore(path: ":memory:") }
    }

    private static let database = QuranDatabase()

    private func snapshot(mistakes: Set<Int> = [12], revealed: Set<Int> = Set(10...14)) -> TrackerSnapshot {
        var s = TrackerSnapshot()
        s.phase = .finished
        s.committed.revealed = revealed
        s.committed.mistakeWords = mistakes
        s.committed.offsets = [10: 16_000, 12: 48_000]
        for flat in mistakes { s.statuses[flat] = .correctAfterMistake }
        s.committed.attempts = mistakes.map { Attempt(flat: $0, heard: "x", start: 0, end: 1) }
        return s
    }

    private func fin(_ state: RecitationBarState, _ recording: Result<Recording, Error>?) -> RecitationSession.Finished {
        .init(recording: recording, snapshot: state.tracking, date: Date(timeIntervalSince1970: 5), duration: 3)
    }

    private final class Names: @unchecked Sendable { var list: [String] = [] }

    private func make(_ box: Box, state: RecitationBarState, fail: Bool = false, discarded: @escaping @Sendable (String) -> Void = { _ in }) -> SessionSaving {
        SessionSaving(state: state,
                      makeStore: { box.saves += 1; if fail { throw SessionStoreError(message: "disk full") }; return box.store },
                      database: { Self.database }, discard: discarded, tooShortFor: .milliseconds(30))
    }

    // MARK: Record building

    @Test func buildsTheRecordFromTheSnapshot() throws {
        let r = try #require(SessionRecordBuilder.build(snapshot: snapshot(), database: Self.database, date: Date(timeIntervalSince1970: 5),
                                                         duration: 42, audioPath: "a.m4a"))
        #expect(r.firstFlat == 10 && r.lastFlat == 14)
        #expect(r.firstPage == 1 && r.lastPage == 1)
        #expect(r.accuracy == 0.8 && r.durationSeconds == 42 && r.audioPath == "a.m4a")
        #expect(r.words.map(\.flat) == [10, 11, 12, 13, 14])
        #expect(r.words.first { $0.flat == 12 }?.outcome == .mistake)
        #expect(r.words.first { $0.flat == 10 }?.audioOffset == 1)  // 16 000 samples at 16 kHz
        #expect(r.mistakes.map(\.flat) == [12] && r.mistakes[0].audioOffset == 3)
        #expect(r.mistakes[0].expected == Self.database.flatWords[12].rawWord)
    }

    /// The tracker counts samples at the recorder's rate, so a sample count divided by it is the position in the recording file (#94).
    @Test func trackerClockIsTheRecordingClock() throws {
        #expect(SessionRecorder.sampleRate == 16_000)
        var s = snapshot()
        s.committed.offsets[10] = 16_000 * 90 + 8_000
        let r = try #require(SessionRecordBuilder.build(snapshot: s, database: Self.database, date: Date(), duration: 120, audioPath: "a.m4a"))
        #expect(r.words.first { $0.flat == 10 }?.audioOffset == 90.5)
    }

    @Test func storeClampsOffsetsToTheDuration() throws {
        let store = try SessionStore(path: ":memory:")
        let rec = SessionRecord(date: Date(), firstFlat: 10, lastFlat: 11, firstPage: 1, lastPage: 1, accuracy: 0.5, durationSeconds: 5, audioPath: "a.m4a",
                                words: [WordResult(flat: 10, outcome: .correct, audioOffset: 5.3), WordResult(flat: 11, outcome: .mistake, audioOffset: 2)],
                                mistakes: [MistakeRecord(flat: 11, expected: "x", heard: nil, type: .wrong, audioOffset: 9)])
        let back = try #require(store.session(id: try store.save(rec)))
        #expect(back.words.map(\.audioOffset) == [5, 2] && back.mistakes.map(\.audioOffset) == [5])
    }

    @Test func noRecordingMeansNoOffsets() throws {
        let r = try #require(SessionRecordBuilder.build(snapshot: snapshot(), database: Self.database, date: Date(), duration: 1, audioPath: nil))
        #expect(r.audioPath == nil)
        #expect(r.words.allSatisfy { $0.audioOffset == nil } && r.mistakes.allSatisfy { $0.audioOffset == nil })
        _ = try SessionStore(path: ":memory:").save(r)  // the store would throw on offsets without a file
    }

    /// Marked correct while reciting (#211): saved as marked, scored like `SessionStore.setMarked`, and the store can undo it afterwards.
    @Test func liveMarkIsSavedAsMarkedCorrect() throws {
        let r = try #require(SessionRecordBuilder.build(snapshot: snapshot(), database: Self.database, date: Date(), duration: 1, audioPath: nil,
                                                         markedCorrect: [12, 99]))  // 99 was never a mistake: ignored
        #expect(r.accuracy == 1.0)
        #expect(r.words.filter(\.markedCorrect).map(\.flat) == [12])
        #expect(r.mistakes.map(\.flat) == [12])  // the mistake row stays
        let store = try SessionStore(path: ":memory:")
        let id = try store.save(r)
        #expect(try store.setMarked(sessionID: id, flat: 12, false) == 0.8)
    }

    @Test func nothingRecitedBuildsNothing() {
        #expect(SessionRecordBuilder.build(snapshot: snapshot(mistakes: [], revealed: []), database: Self.database, date: Date(), duration: 1, audioPath: nil) == nil)
    }

    // MARK: Saving

    /// The owner's bug: at Done the page already shows the recited words, but the tracker commits them only when it ends. Judging
    /// "too short" from that snapshot threw away a whole ayah.
    @Test func doneDoesNotJudgeFromTheSnapshotBeforeTheTrackerEnds() async throws {
        let start = Q.flat(32, 2)
        var tracker = RecitationTracker(reference: Q.reference)
        tracker.asr(ASRUpdate(windowID: 0, windowStart: 0, final: [], tentative: (0..<6).map { word(Q.text(start + $0), 1 + $0) }))
        tracker.clock(20 * blockSamples)
        let state = RecitationBarState(), box = try Box()
        state.tracking = tracker.snapshot
        #expect(state.tracking?.committed.revealed.isEmpty == true && state.tracking?.statuses.isEmpty == false)  // what the bug saw
        let saving = make(box, state: state)
        saving.begin()
        #expect(state.afterDone == .saving)
        tracker.end()
        await saving.finished(.init(recording: nil, snapshot: tracker.snapshot, date: Date(timeIntervalSince1970: 5), duration: 4))
        let row = try #require(try box.store.sessions().first)
        #expect(row.firstFlat == start && row.lastFlat == start + 5)
        #expect(state.afterDone == .saved(id: row.id, percent: 100, mistakes: 0, hasRecording: false))
    }

    /// Quit waits for the session loop's hook, so the row must be written when `persist` returns: no main-actor hop, no later task.
    @Test func persistWritesTheRowBeforeItReturns() async throws {
        let box = try Box()
        let f = RecitationSession.Finished(recording: .success(Recording(audioPath: "a.m4a", seconds: 3)), snapshot: snapshot(),
                                           date: Date(timeIntervalSince1970: 5), duration: 3)
        nonisolated(unsafe) let database = Self.database
        let outcome = await Task.detached { SessionSaveOutcome.persist(f, database: database, makeStore: { box.store }, discard: { _ in }) }.value
        guard case .saved(_, let id) = outcome else { Issue.record("not saved: \(outcome)"); return }
        let row = try #require(try box.store.session(id: id))  // read at once, with nothing else run on the main actor
        #expect(row.audioPath == "a.m4a" && row.mistakes.count == 1 && row.durationSeconds == 3)
    }

    @Test func savesOnceAndShowsTheResult() async throws {
        let state = RecitationBarState(), box = try Box()
        state.tracking = snapshot()
        let saving = make(box, state: state)
        saving.begin()
        #expect(state.afterDone == .saving)
        await saving.finished(fin(state, .success(Recording(audioPath: "a.m4a", seconds: 3))))
        #expect(box.saves == 1)
        let rows = try box.store.sessions()
        #expect(rows.count == 1 && rows[0].audioPath == "a.m4a")
        #expect(state.afterDone == .saved(id: rows[0].id, percent: 80, mistakes: 1, hasRecording: true))
        #expect(state.pendingSession == nil)
    }

    @Test func recordingOffSavesWithoutAudio() async throws {
        let state = RecitationBarState(), box = try Box()
        state.tracking = snapshot()
        await make(box, state: state).finished(fin(state, nil))
        let row = try #require(box.store.sessions().first)
        #expect(row.audioPath == nil)
        #expect(state.afterDone == .saved(id: row.id, percent: 80, mistakes: 1, hasRecording: false))
    }

    @Test func failedRecordingStillSavesTheSession() async throws {
        let state = RecitationBarState(), box = try Box()
        state.tracking = snapshot()
        await make(box, state: state).finished(fin(state, .failure(RecordingError(message: "nothing recorded"))))
        #expect(try box.store.sessions().count == 1)
        #expect(state.afterDone == .saved(id: try #require(box.store.sessions().first).id, percent: 80, mistakes: 1, hasRecording: false))
    }

    @Test func retryAfterFailureSavesTheSameSession() async throws {
        let state = RecitationBarState(), box = try Box()
        state.tracking = snapshot()
        nonisolated(unsafe) var broken = true
        let saving = SessionSaving(state: state, makeStore: { if broken { throw SessionStoreError(message: "locked") }; return box.store },
                                   database: { Self.database }, discard: { _ in })
        await saving.finished(fin(state, nil))
        #expect(state.afterDone == .failed(percent: 80, mistakes: 1))
        broken = false
        await saving.retry()
        let rows = try box.store.sessions()
        #expect(rows.count == 1)
        #expect(state.afterDone == .saved(id: rows[0].id, percent: 80, mistakes: 1, hasRecording: false))
    }

    @Test func dismissDropsTheFailure() async throws {
        let state = RecitationBarState(), box = try Box()
        state.tracking = snapshot()
        let saving = make(box, state: state, fail: true)
        await saving.finished(fin(state, nil))
        saving.dismiss()
        #expect(state.afterDone == nil)
        await saving.retry()  // nothing to retry
        #expect(state.afterDone == nil)
    }

    @Test func tooShortSavesNothingAndDiscardsTheAudio() async throws {
        let state = RecitationBarState(), box = try Box()
        state.tracking = snapshot(mistakes: [], revealed: [])
        let names = Names()
        let saving = make(box, state: state) { names.list.append($0) }
        saving.begin()
        #expect(state.afterDone == .saving)  // too short is decided from the final snapshot only
        await saving.finished(fin(state, .success(Recording(audioPath: "a.m4a", seconds: 1))))
        #expect(box.saves == 0 && names.list == ["a.m4a"])
        #expect(try box.store.sessions().isEmpty)
        for _ in 0..<100 where state.afterDone != nil { try await Task.sleep(for: .milliseconds(50)) }  // generous: the full suite loads the main actor
        #expect(state.afterDone == nil)  // the chip goes by itself
    }

    @Test func aNewRecitationClearsTheResultAndIgnoresALateSave() async throws {
        let state = RecitationBarState(), box = try Box()
        state.tracking = snapshot()
        let saving = SessionSaving(state: state, makeStore: { Thread.sleep(forTimeInterval: 0.2); return box.store },
                                   database: { Self.database }, discard: { _ in })
        saving.begin()
        let late = Task { await saving.finished(fin(state, nil)) }
        try await Task.sleep(for: .milliseconds(60))
        #expect(state.afterDone == .saving && state.pendingSession != nil)
        state.startRecording()
        #expect(state.afterDone == nil)
        await late.value
        state.endRecording()
        #expect(state.afterDone == nil)  // the session is saved, its result is not drawn over the new recitation
        #expect(try box.store.sessions().count == 1)
    }

    // MARK: #113 late saves

    private func late(_ box: Box, state: RecitationBarState, broken: @escaping @Sendable () -> Bool) -> SessionSaving {
        SessionSaving(state: state, makeStore: { if broken() { throw SessionStoreError(message: "locked") }; return box.store },
                      database: { Self.database }, discard: { _ in })
    }

    /// An older save finishing while a newer one is saving must leave the newer row alone and draw nothing.
    @Test func anOlderSaveNeverClearsANewerRecitationsRow() async throws {
        let state = RecitationBarState(), box = try Box()
        state.tracking = snapshot()
        let saving = make(box, state: state)
        state.startRecording()
        let first = saving.begin()
        state.endRecording(); state.startRecording()  // a second recitation begins
        let second = saving.begin()
        state.tracking = snapshot()
        #expect(state.afterDone == .saving)
        saving.present(.tooShort, ticket: first)  // the first one finishes late
        #expect(state.afterDone == .saving, "the newer Saving state stays")
        saving.present(.failed(try #require(SessionRecordBuilder.build(snapshot: snapshot(), database: Self.database, date: Date(), duration: 3, audioPath: nil))), ticket: first)
        #expect(state.afterDone == .saving)
        #expect(state.unsavedCount == 1)
        _ = second
    }

    @Test func pendingRowSurvivesAnOlderOutcome() async throws {
        let state = RecitationBarState(), box = try Box()
        let saving = make(box, state: state)
        state.tracking = snapshot(); state.startRecording()
        let first = saving.begin()
        state.endRecording(); state.startRecording()
        state.tracking = snapshot()
        let second = saving.begin()
        #expect(state.pendingSession != nil)
        saving.present(.tooShort, ticket: first)
        #expect(state.pendingSession != nil, "History's Saving row belongs to the newer recitation")
        saving.present(.tooShort, ticket: second)
        #expect(state.pendingSession == nil)
    }

    @Test func lateFailureIsKeptAndRetrySavesIt() async throws {
        let state = RecitationBarState(), box = try Box()
        let broken = OSAtomicFlag(true)
        let saving = late(box, state: state) { broken.value }
        state.tracking = snapshot(); state.startRecording()
        let first = saving.begin()
        state.endRecording(); state.startRecording()  // newer recitation started before the save came back
        await saving.finished(fin(state, nil), ticket: first)
        #expect(state.unsavedCount == 1 && saving.lateUnsaved.count == 1)
        state.beginPreparing()
        #expect(state.unsavedCount == 1, "starting another recitation keeps the toast")
        await saving.retryLateUnsaved()
        #expect(state.unsavedCount == 1 && saving.lateUnsaved.count == 1, "still failing")
        broken.value = false
        await saving.retryLateUnsaved()
        #expect(saving.lateUnsaved.isEmpty && state.unsavedCount == 0)
        #expect(try box.store.sessions().count == 1)
    }

    /// The save toast has its own slot: a mic failure neither hides it nor is hidden by it, in either order.
    @Test func micToastAndSaveToastDoNotShareASlot() async throws {
        for saveFirst in [true, false] {
            let state = RecitationBarState(), box = try Box()
            let saving = late(box, state: state) { true }
            state.tracking = snapshot(); state.startRecording()
            let first = saving.begin()
            state.endRecording(); state.startRecording()
            if saveFirst {
                await saving.finished(fin(state, nil), ticket: first)
                state.failToStart(.micFailed)
            } else {
                state.failToStart(.micFailed)
                await saving.finished(fin(state, nil), ticket: first)
            }
            #expect(state.startFailure == .micFailed && state.unsavedCount == 1 && saving.lateUnsaved.count == 1, "saveFirst \(saveFirst)")
            state.startFailure = nil  // the mic toast times out
            #expect(state.unsavedCount == 1, "the save toast has no timeout of its own")
        }
    }

    @Test func saveFailureToastActionIsRetry() {
        #expect(StartFailure.saveFailed.action == .retrySave)
        #expect(StartFailure.saveFailed.announcement(in: .arabic) != StartFailure.saveFailed.announcement(in: .english))
    }
}

private final class OSAtomicFlag: @unchecked Sendable {
    private let lock = NSLock(); private var v: Bool
    init(_ v: Bool) { self.v = v }
    var value: Bool { get { lock.withLock { v } } set { lock.withLock { v = newValue } } }
}
