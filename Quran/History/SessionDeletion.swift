import Foundation

/// Deleting a saved session (#41): its row (words and mistakes go with it) and its own recording, nothing else.
nonisolated enum SessionDeletion {
    /// The row goes first: if that fails nothing is lost. The recording is removed only by its stored file name, inside `folder`, and
    /// only when no other row points to it. A missing file is fine; one that cannot be removed is left for the orphan sweep.
    /// Returns false when the session was not there.
    @discardableResult
    static func delete(id: Int64, store: SessionStore, folder: URL?) throws -> Bool {
        guard let record = try store.session(id: id) else { return false }
        try store.delete(id: id)
        if let name = record.audioPath, let folder, !(try store.audioPaths()).contains(name) { try? RecordingStore.delete(name, in: folder) }
        return true
    }
}
