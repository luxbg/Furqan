import Foundation

/// Turns the tracker's final snapshot into the History record (#29).
nonisolated enum SessionRecordBuilder {
    /// nil when nothing was recited (no revealed word, no mistake): there is nothing to save.
    /// `audioPath` nil = no recording; then no word or mistake carries an audio offset (the store refuses offsets without a file).
    static func build(snapshot: TrackerSnapshot, database: QuranDatabase, date: Date, duration: Double, audioPath: String?,
                      markedCorrect: Set<Int> = []) -> SessionRecord? {
        let c = snapshot.committed
        let touched = c.revealed.union(c.mistakeWords).sorted()
        guard let first = touched.first, let last = touched.last else { return nil }
        func offset(_ flat: Int) -> Double? {
            guard audioPath != nil, let sample = c.offsets[flat] else { return nil }
            return Double(sample) / SessionRecorder.sampleRate
        }
        func page(_ flat: Int) -> Int { database.flatIndicesByPage.first { $0.value.contains(flat) }?.key ?? 1 }
        let pages = [page(first), page(last)]
        let mistakes: [MistakeRecord] = c.mistakeWords.sorted().map { flat in
            if snapshot.status(of: flat) == .hinted {  // shown by the hint key (#44): nothing heard counts
                return MistakeRecord(flat: flat, expected: database.flatWords[flat].rawWord, heard: nil, type: .revealed, audioOffset: offset(flat))
            }
            guard let info = MistakeInfo(flat: flat, snapshot: snapshot, database: database) else {
                return MistakeRecord(flat: flat, expected: database.flatWords[flat].rawWord, heard: nil, type: .wrong, audioOffset: offset(flat))
            }
            return MistakeRecord(flat: flat, expected: info.expected, heard: info.heard.isEmpty ? nil : info.heard,
                                 type: info.reason == .skipped ? .skipped : .wrong, audioOffset: offset(flat))
        }
        // Same step as `SessionStore.setMarked`: one word of the session each.
        let marked = markedCorrect.intersection(c.mistakeWords)
        return SessionRecord(
            date: date, firstFlat: first, lastFlat: last, firstPage: pages.min()!, lastPage: pages.max()!,
            accuracy: Double(c.revealed.subtracting(c.mistakeWords).count + marked.count) / Double(touched.count), durationSeconds: max(0, duration), audioPath: audioPath,
            words: touched.map { WordResult(flat: $0, outcome: c.mistakeWords.contains($0) ? .mistake : .correct, markedCorrect: marked.contains($0), audioOffset: offset($0)) },
            mistakes: mistakes,
            heard: snapshot.heard.map { HeardWord(flat: $0.flat, text: $0.heard, audioOffset: audioPath == nil ? nil : Double($0.start) / SessionRecorder.sampleRate) })
    }
}

/// What saving a finished session came to, decided off the main thread.
nonisolated enum SessionSaveOutcome: Sendable {
    case saved(SessionRecord, id: Int64)
    case failed(SessionRecord)
    case tooShort
}

nonisolated extension SessionSaveOutcome {
    /// Builds the record and writes it, synchronously: the session loop calls this before it counts as finished, and quitting waits
    /// for it (`RecitationSession.shutdown`). A too-short session saves nothing and its audio file is deleted.
    static func persist(_ f: RecitationSession.Finished, database: QuranDatabase, makeStore: () throws -> SessionStore,
                        discard: (String) -> Void) -> SessionSaveOutcome {
        let audio = try? f.recording?.get()
        guard let snapshot = f.snapshot,
              let record = SessionRecordBuilder.build(snapshot: snapshot, database: database, date: f.date, duration: f.duration,
                                                      audioPath: audio?.audioPath, markedCorrect: f.markedCorrect) else {
            if let audio { discard(audio.audioPath) }  // nothing links to this file, so it would only wait for the orphan sweep
            return .tooShort
        }
        return save(record, makeStore: makeStore)
    }

    static func save(_ record: SessionRecord, makeStore: () throws -> SessionStore) -> SessionSaveOutcome {
        do { return .saved(record, id: try makeStore().save(record)) } catch { return .failed(record) }
    }
}

/// Names one save: the recitation epoch at its Done. The session's finish hook carries it, so an outcome that arrives late still knows
/// which recitation it belongs to (#113).
@MainActor
final class SaveTicket {
    fileprivate(set) var epoch: Int?
}

/// Shows the outcome of the save on the bar (`RecitationBarState.afterDone`). The save itself is `SessionSaveOutcome.persist`; everything
/// it needs from outside is injected, so tests use an in-memory store and no recording folder.
@MainActor
final class SessionSaving {
    private let state: RecitationBarState
    private let makeStore: @Sendable () throws -> SessionStore
    private let database: () -> QuranDatabase
    private let discard: @Sendable (String) -> Void
    private let tooShortFor: Duration
    private var unsaved: SessionRecord?
    private var tooShortTask: Task<Void, Never>?
    /// The epoch of the latest Done; Try again and Dismiss act on that one.
    private var epoch = 0
    /// The epoch whose placeholder row `state.pendingSession` shows.
    private var pendingEpoch: Int?
    /// Sessions whose save failed after a newer recitation began: kept in memory until retried or the app quits.
    private(set) var lateUnsaved: [SessionRecord] = []

    /// How long "Too short to save" shows.
    static let tooShortDuration: Duration = .seconds(4)

    /// The real store and recording folder.
    nonisolated static let defaultStore: @Sendable () throws -> SessionStore = { try SessionStore() }
    nonisolated static let defaultDiscard: @Sendable (String) -> Void = { path in
        if let folder = try? RecordingStore.existingFolder() { try? RecordingStore.delete(path, in: folder) }
    }

    init(state: RecitationBarState,
         makeStore: @escaping @Sendable () throws -> SessionStore = SessionSaving.defaultStore,
         database: @escaping () -> QuranDatabase = { RecitationResources.database() },
         discard: @escaping @Sendable (String) -> Void = SessionSaving.defaultDiscard,
         tooShortFor: Duration = SessionSaving.tooShortDuration) {
        self.state = state; self.makeStore = makeStore; self.database = database; self.discard = discard; self.tooShortFor = tooShortFor
    }

    /// Done was tapped: the bar says "Saving…" before the audio file has even closed. Whether the session was too short is decided
    /// only from the final snapshot (`present`): words the page already shows may still be uncommitted until the tracker ends.
    @discardableResult
    func begin(_ given: SaveTicket? = nil) -> SaveTicket {
        let ticket = given ?? SaveTicket()
        epoch = state.afterDoneEpoch
        ticket.epoch = epoch
        pendingEpoch = epoch
        state.afterDone = .saving
        let shown = state.tracking?.statuses.filter { [.correct, .correctAfterMistake, .mistakeLive, .mistakeCommitted].contains($0.value) }.keys
        if let first = shown?.min(), let last = shown?.max() {
            state.pendingSession = PendingSession(date: state.startDate ?? Date(), firstFlat: first, lastFlat: last)
        }
        return ticket
    }

    /// The session loop ended and the audio file is closed; the app's `onFinished` hook saves on the loop's thread and hands the
    /// outcome here.
    /// `ticket` names the recitation the outcome belongs to; without one it is the latest Done's.
    func present(_ outcome: SessionSaveOutcome, ticket: SaveTicket? = nil) {
        let mine = ticket?.epoch ?? epoch
        if pendingEpoch == mine { state.pendingSession = nil; pendingEpoch = nil }  // never the row of a newer recitation
        guard mine == state.afterDoneEpoch else {  // a new recitation started meanwhile; the row is saved, the result is not drawn
            if case .failed(let record) = outcome { lateUnsaved.append(record); state.unsavedCount = lateUnsaved.count }
            return
        }
        switch outcome {
        case .saved(let record, let id):
            unsaved = nil
            state.reviewSession = id
            let marked = Set(record.words.filter(\.markedCorrect).map(\.flat))
            state.markedCorrect = marked  // marked while reciting
            state.afterDone = .saved(id: id, percent: Int((record.accuracy * 100).rounded()), mistakes: record.mistakes.filter { !marked.contains($0.flat) }.count,
                                     hasRecording: record.audioPath != nil)
        case .failed(let record):
            unsaved = record
            let marked = Set(record.words.filter(\.markedCorrect).map(\.flat))
            state.afterDone = .failed(percent: Int((record.accuracy * 100).rounded()), mistakes: record.mistakes.filter { !marked.contains($0.flat) }.count)
        case .tooShort:
            showTooShort()
        }
    }

    /// The same work as the app's hook, off the main thread (tests).
    func finished(_ f: RecitationSession.Finished, ticket: SaveTicket? = nil) async {
        let make = makeStore, discard = discard, db = database()
        nonisolated(unsafe) let database = db
        present(await Task.detached { SessionSaveOutcome.persist(f, database: database, makeStore: make, discard: discard) }.value, ticket: ticket)
    }

    /// Try again: the session is still in memory.
    func retry() async {
        guard let record = unsaved else { return }
        let epoch = state.afterDoneEpoch
        self.epoch = epoch
        state.afterDone = .saving
        let make = makeStore
        present(await Task.detached { SessionSaveOutcome.save(record, makeStore: make) }.value)
    }

    /// The toast's Try again: saves the sessions kept from late failures; any that fail again keep the toast.
    func retryLateUnsaved() async {
        let records = lateUnsaved
        lateUnsaved = []
        let make = makeStore
        for record in records {
            if case .failed(let again) = await Task.detached(operation: { SessionSaveOutcome.save(record, makeStore: make) }).value { lateUnsaved.append(again) }
        }
        state.unsavedCount = lateUnsaved.count
    }

    /// Dismiss after a failure (or the ×): the unsaved session is dropped.
    func dismiss() {
        unsaved = nil
        state.afterDone = nil
    }

    private func showTooShort() {
        state.afterDone = .tooShort
        tooShortTask?.cancel()
        let epoch = state.afterDoneEpoch, wait = tooShortFor
        tooShortTask = Task { @MainActor [state] in
            try? await Task.sleep(for: wait)
            if !Task.isCancelled, epoch == state.afterDoneEpoch, state.afterDone == .tooShort { state.afterDone = nil }
        }
    }
}
