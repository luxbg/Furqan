import Foundation

/// Deleting a saved session (#41): its row (words and mistakes go with it) and its own recording, nothing else.
nonisolated enum SessionDeletion {
    /// The recording goes first (only by its stored bare file name, inside `folder`, and only when no other row points to it):
    /// if it cannot be removed this throws and the row stays, so nothing is half-deleted and the user can retry. A missing file is
    /// fine, and a stored name that is not a bare file name is never followed (the row is still removed). Returns false when the
    /// session was not there.
    @discardableResult
    static func delete(id: Int64, store: SessionStore, folder: URL?) throws -> Bool {
        guard let record = try store.session(id: id) else { return false }
        if let name = record.audioPath, let folder, (try? RecordingStore.checkName(name)) != nil, try store.audioPaths(excluding: id).contains(name) == false {
            try RecordingStore.delete(name, in: folder)
        }
        try store.delete(id: id)
        return true
    }
}
