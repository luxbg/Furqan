import Foundation
import Observation

/// What the History and data pane (#46, #47) reads and does. The store and the recordings folder are injected, so tests and review
/// screenshots (QURAN_HISTORY_FIXTURE) never touch the real ones.
@MainActor @Observable
final class HistoryDataModel {
    enum Failure: Equatable { case delete, export }

    private(set) var storage = HistoryData.Storage()
    private(set) var failure: Failure?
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
