import Foundation

/// When to point at the eye: the reciter has been quiet for `silenceDelay` seconds since they last spoke, tapped the eye or started.
/// Pure time arithmetic on a clock the caller supplies, so tests need no waiting. It knows nothing about the score.
struct StallNudge {
    /// Seconds of silence before the eye is pointed out.
    static let silenceDelay: TimeInterval = 8

    private var quietSince: TimeInterval?

    /// Speech, an eye tap, or the start of a session: the quiet period begins again from `now`.
    mutating func restart(at now: TimeInterval) { quietSince = now }

    /// No session: nothing is due.
    mutating func stop() { quietSince = nil }

    func isDue(at now: TimeInterval) -> Bool {
        guard let quietSince else { return false }
        return now - quietSince >= Self.silenceDelay
    }
}
