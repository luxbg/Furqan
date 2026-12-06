import Foundation

/// What the audio system told us mid-recitation (#60). Built from iOS notifications in `SystemAudioEvents`; plain values so the decision is testable on the Mac.
nonisolated enum AudioEvent: Equatable, Sendable {
    case interruptionBegan          // a call, Siri, an alarm took the microphone
    case interruptionEnded
    case routeChanged(inputChanged: Bool)   // headphones in/out, Bluetooth connect/drop; only a changed input matters
    case mediaServicesReset
    case engineConfigChanged        // the engine stopped itself (format or route changed under it)
    case enteredBackground
}

/// Why a recitation was ended for the person; each maps to a toast.
nonisolated enum AudioInterruption: Equatable, Sendable {
    case paused, leftScreen

    var failure: StartFailure { self == .paused ? .interrupted : .leftScreen }

    /// nil = carry on. An interruption always ends the session (it is saved like Done): resuming a tracker over a gap in the
    /// audio would score the gap as skipped words, so "resume" is a new start.
    static func decide(_ event: AudioEvent) -> AudioInterruption? {
        switch event {
        case .interruptionBegan, .mediaServicesReset, .engineConfigChanged, .routeChanged(inputChanged: true): .paused
        case .enteredBackground: .leftScreen
        case .interruptionEnded, .routeChanged(inputChanged: false): nil
        }
    }
}

nonisolated protocol AudioEventSource: AnyObject {
    /// Starts delivering events (any thread) until `stop()`.
    func start(_ handler: @escaping @Sendable (AudioEvent) -> Void)
    func stop()
}

/// Runs the decision on a source's events; reports the first interruption only (the rest are echoes of it).
nonisolated final class InterruptionGuard: @unchecked Sendable {
    private let source: AudioEventSource
    private let lock = NSLock()
    private var fired = false

    init(source: AudioEventSource, onInterrupt: @escaping @Sendable (AudioInterruption) -> Void) {
        self.source = source
        source.start { [weak self] event in
            guard let self, let reason = AudioInterruption.decide(event) else { return }
            self.lock.lock(); defer { self.lock.unlock() }
            guard !self.fired else { return }
            self.fired = true
            onInterrupt(reason)
        }
    }

    func stop() { source.stop() }
}

/// A source that can end its own session (the iOS microphone); `RecitationSession` wires `onInterrupt`.
nonisolated protocol InterruptibleAudio: AudioSource {
    var onInterrupt: (@Sendable (AudioInterruption) -> Void)? { get set }
}
