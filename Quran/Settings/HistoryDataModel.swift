import Foundation
import Observation

/// What the History and data pane (#46, #47) reads and does. The store and the recordings folder are injected, so tests and review
/// screenshots (QURAN_HISTORY_FIXTURE) never touch the real ones.
@MainActor @Observable
final class HistoryDataModel {
    enum Failure: Equatable { case delete, export }
    /// A shorter history period that is waiting for the person's yes: what it would delete now.
    struct RetentionChange: Identifiable, Equatable {
        var days: Int; var sessions: Int; var recordings: Int
        var id: Int { days }
    }

    private(set) var storage = HistoryData.Storage()
    private(set) var failure: Failure?
    private(set) var pendingRetention: RetentionChange?
    @ObservationIgnored var now: () -> Date = { Date() }
    @ObservationIgnored var calendar = Calendar.current
    @ObservationIgnored private let makeStore: () throws -> SessionStore
    @ObservationIgnored private let folder: () -> URL?
    @ObservationIgnored private let databaseURL: () -> URL?
    @ObservationIgnored private var store: SessionStore?

    init(store: @escaping () throws -> SessionStore, folder: @escaping () -> URL?, databaseURL: @escaping () -> URL?) {
        makeStore = store; self.folder = folder; self.databaseURL = databaseURL
    }

    /// The real history and recordings, or the fixture history when QURAN_HISTORY_FIXTURE is set (debug builds).
    static func live() -> HistoryDataModel {
        #if DEBUG
        if let fixture = HistoryFixtures.store() { return HistoryDataModel(store: { fixture }, folder: { nil }, databaseURL: { nil }) }
        #endif
        return HistoryDataModel(store: SessionSaving.defaultStore, folder: { try? RecordingStore.existingFolder() },
                                databaseURL: { (try? SessionStore.defaultPath()).map { URL(fileURLWithPath: $0) } })
    }

    private func openStore() throws -> SessionStore {
        if let store { return store }
        let s = try makeStore(); store = s; return s
    }

    func refresh() {
        storage = (try? openStore()).flatMap { try? HistoryData.storage(store: $0, folder: folder(), databaseURL: databaseURL()) } ?? HistoryData.Storage()
    }

    /// The person picked a history period. Forever or a longer one just takes effect. A shorter one that would delete something waits
    /// in `pendingRetention` for `confirmRetention`: nothing is deleted or saved until then (`cancelRetention` drops it).
    func chooseHistoryRetention(_ days: Int?, settings: AppSettings) {
        pendingRetention = nil
        guard let days else { settings.keepHistoryDays = nil; return }
        let shorter = settings.keepHistoryDays.map { days < $0 } ?? true
        guard shorter else { settings.keepHistoryDays = days; return }
        guard let store = try? openStore(), let n = try? HistoryData.countOlderThan(days: days, now: now(), calendar: calendar, store: store) else { failure = .delete; return }
        if n.sessions == 0 { settings.keepHistoryDays = days } else { pendingRetention = RetentionChange(days: days, sessions: n.sessions, recordings: n.recordings) }
    }

    /// Saves the period and deletes what it makes old, right now.
    func confirmRetention(settings: AppSettings) {
        guard let change = pendingRetention else { return }
        // The count was read when the sheet opened. Re-read it: if more or fewer would go now, show that and delete nothing yet.
        guard let store = try? openStore(), let n = try? HistoryData.countOlderThan(days: change.days, now: now(), calendar: calendar, store: store) else { pendingRetention = nil; failure = .delete; return }
        guard n.sessions == change.sessions, n.recordings == change.recordings else {
            if n.sessions == 0 { pendingRetention = nil; settings.keepHistoryDays = change.days } else { pendingRetention = RetentionChange(days: change.days, sessions: n.sessions, recordings: n.recordings) }
            return
        }
        pendingRetention = nil
        run(.delete) { store, folder in
            try HistoryData.applyHistoryRetention(days: change.days, now: now(), calendar: calendar, store: store, folder: folder)
            settings.keepHistoryDays = change.days
        }
    }

    func cancelRetention() { pendingRetention = nil }

    func deleteAllRecordings() {
        run(.delete) { try HistoryData.deleteAllRecordings(store: $0, folder: $1) }
    }

    /// Deletes every session and recording. Does nothing at all unless the person ticked "I understand": the button is disabled
    /// until then, and this is the second lock.
    func deleteAll(acknowledged: Bool) {
        guard acknowledged else { return }
        run(.delete) { try HistoryData.deleteAll(store: $0, folder: $1) }
    }

    func export(to url: URL) {
        failure = nil
        do { try HistoryData.exportJSON(store: try openStore()).write(to: url, options: .atomic) } catch { failure = .export }
    }

    private func run(_ kind: Failure, _ body: (SessionStore, URL?) throws -> Void) {
        failure = nil
        do { try body(try openStore(), folder()) } catch { failure = kind }
        refresh()
    }
}
