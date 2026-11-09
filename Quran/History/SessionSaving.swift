import Foundation

/// Turns the tracker's final snapshot into the History record (#29).
nonisolated enum SessionRecordBuilder {
    /// nil when nothing was recited (no revealed word, no mistake): there is nothing to save.
    /// `audioPath` nil = no recording; then no word or mistake carries an audio offset (the store refuses offsets without a file).
    static func build(snapshot: TrackerSnapshot, database: QuranDatabase, date: Date, duration: Double, audioPath: String?) -> SessionRecord? {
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
            guard let info = MistakeInfo(flat: flat, snapshot: snapshot, database: database) else {
                return MistakeRecord(flat: flat, expected: database.flatWords[flat].rawWord, heard: nil, type: .wrong, audioOffset: offset(flat))
            }
            return MistakeRecord(flat: flat, expected: info.expected, heard: info.heard.isEmpty ? nil : info.heard,
                                 type: info.reason == .skipped ? .skipped : .wrong, audioOffset: offset(flat))
        }
        return SessionRecord(
            date: date, firstFlat: first, lastFlat: last, firstPage: pages.min()!, lastPage: pages.max()!,
            accuracy: snapshot.accuracy, durationSeconds: max(0, duration), audioPath: audioPath,
            words: touched.map { WordResult(flat: $0, outcome: c.mistakeWords.contains($0) ? .mistake : .correct, audioOffset: offset($0)) },
            mistakes: mistakes)
    }
}

/// Runs the save when a recitation ends and reports through `RecitationBarState.afterDone`. Everything it needs from outside
/// is injected, so tests use an in-memory store and no recording folder.
@MainActor
final class SessionSaving {
    private let state: RecitationBarState
    private let makeStore: @Sendable () throws -> SessionStore
    private let database: () -> QuranDatabase
    private let discard: (String) -> Void
    private let tooShortFor: Duration
    private var unsaved: SessionRecord?
    private var tooShortTask: Task<Void, Never>?

    /// How long "Too short to save" shows.
    static let tooShortDuration: Duration = .seconds(4)

    init(state: RecitationBarState,
         makeStore: @escaping @Sendable () throws -> SessionStore = { try SessionStore() },
         database: @escaping () -> QuranDatabase = { RecitationResources.load().0 },
         discard: @escaping (String) -> Void = { path in
             if let folder = try? RecordingStore.existingFolder() { try? RecordingStore.delete(path, in: folder) }
         },
         tooShortFor: Duration = SessionSaving.tooShortDuration) {
        self.state = state; self.makeStore = makeStore; self.database = database; self.discard = discard; self.tooShortFor = tooShortFor
    }

    /// Done was tapped: the bar says what is coming before the audio file has even closed.
    func begin() {
        if state.stats == nil { showTooShort() } else { state.afterDone = .saving }
    }

    /// The session loop ended and the audio file is closed (or recording is off: nil; or it failed: a failure). Builds and saves.
    func stopped(recording: Result<Recording, Error>?) async {
        let audio = try? recording?.get()
        guard let snapshot = state.tracking,
              let record = SessionRecordBuilder.build(snapshot: snapshot, database: database(), date: state.startDate ?? Date(),
                                                      duration: state.elapsed, audioPath: audio?.audioPath) else {
            if let audio { discard(audio.audioPath) }  // nothing links to this file, so it would only wait for the orphan sweep
            showTooShort()
            return
        }
        await save(record)
    }

    func save(_ record: SessionRecord) async {
        let epoch = state.afterDoneEpoch
        unsaved = record
        state.afterDone = .saving
        state.pendingSession = PendingSession(date: record.date, firstFlat: record.firstFlat, lastFlat: record.lastFlat)
        let make = makeStore
        let result = await Task.detached { Result { try make().save(record) } }.value
        state.pendingSession = nil
        guard epoch == state.afterDoneEpoch else { return }  // a new recitation started meanwhile; the row is saved, the result is not shown
        let percent = Int((record.accuracy * 100).rounded())
        switch result {
        case .success(let id):
            unsaved = nil
            state.afterDone = .saved(id: id, percent: percent, mistakes: record.mistakes.count, hasRecording: record.audioPath != nil)
        case .failure:
            state.afterDone = .failed(percent: percent, mistakes: record.mistakes.count)
        }
    }

    /// Try again: the session is still in memory.
    func retry() async {
        guard let unsaved else { return }
        await save(unsaved)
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
