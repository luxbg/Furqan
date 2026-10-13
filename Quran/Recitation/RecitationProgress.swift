import Foundation
import Observation

/// UI-facing recitation progress, owned by `ContentView` via `@State` and
/// written to from `RecitationSession`'s tick loop on the main actor - the
/// same pattern `RecitationBarState.liveTranscript` already uses. Kept
/// separate from `RecitationBarState` since this is consumed by every
/// mounted `MushafPageView` (potentially dozens), not just the bottom
/// control bar.
@Observable
final class RecitationProgress {
    private(set) var snapshot = RecitationProgressSnapshot.empty
    private(set) var isActive = false

    var activePage: Int? { snapshot.activePage }

    func beginSession() {
        isActive = true
        snapshot = .empty
    }

    func endSession() {
        isActive = false
        snapshot = .empty
    }

    func apply(_ snapshot: RecitationProgressSnapshot) {
        self.snapshot = snapshot
    }
}
