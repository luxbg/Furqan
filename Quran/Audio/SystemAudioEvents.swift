#if os(iOS)
import AVFoundation
import UIKit

/// The iOS notifications behind `AudioEvent`; nothing here decides anything (see `AudioInterruption.decide`).
nonisolated final class SystemAudioEvents: AudioEventSource {
    private let engine: AVAudioEngine
    /// The input ports in use when the capture began: a route change only counts if it moved off these.
    private let route: [String]
    private var tokens: [NSObjectProtocol] = []

    init(engine: AVAudioEngine, route: [String]) {
        self.engine = engine
        self.route = route
    }

    func start(_ handler: @escaping @Sendable (AudioEvent) -> Void) {
        let center = NotificationCenter.default
        let session = AVAudioSession.sharedInstance()
        let route = route
        tokens = [
            center.addObserver(forName: AVAudioSession.interruptionNotification, object: session, queue: nil) { note in
                let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
                handler(raw == AVAudioSession.InterruptionType.began.rawValue ? .interruptionBegan : .interruptionEnded)
            },
            center.addObserver(forName: AVAudioSession.routeChangeNotification, object: session, queue: nil) { _ in
                handler(.routeChanged(inputChanged: AVAudioSession.sharedInstance().currentRoute.inputs.map(\.uid) != route))
            },
            center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: session, queue: nil) { _ in handler(.mediaServicesReset) },
            center.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil) { _ in handler(.engineConfigChanged) },
            center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: nil) { _ in
                // Finalising the recording and the History row must outlive the suspension that follows. shortcut: fixed 10 s
                // grace instead of ending on the session's end; fine while a save takes milliseconds.
                let id = UIApplication.shared.beginBackgroundTask(withName: "finish recitation")
                DispatchQueue.main.asyncAfter(deadline: .now() + 10) { UIApplication.shared.endBackgroundTask(id) }
                handler(.enteredBackground)
            },
        ]
    }

    func stop() {
        tokens.forEach(NotificationCenter.default.removeObserver)
        tokens = []
    }
}
#endif
