import Foundation
import Observation

/// Runs the Audio pane's level meter. The pane calls `tick` about ten times a second; the mic is open only while the pane
/// can be seen, permission is already granted (it never prompts) and no recitation is running. Nothing is stored.
@Observable
final class MicMeter {
    private(set) var access: MicAccess
    private(set) var devices: InputDevices
    private(set) var level = MicLevel()
    private(set) var reciting = false
    private(set) var failed = false

    @ObservationIgnored private let settings: AppSettings
    @ObservationIgnored private let readAccess: () -> MicAccess
    @ObservationIgnored private let readDevices: () -> InputDevices
    @ObservationIgnored private let makeCapture: (String?) -> AudioSource
    @ObservationIgnored private let isReciting: () -> Bool
    @ObservationIgnored private var capture: AudioSource?
    /// The device the capture (or the last failed attempt) is for: its uid, and whether the user chose it.
    @ObservationIgnored private var target: String?
    @ObservationIgnored private var ticks = 0
    @ObservationIgnored private var total = 0
    @ObservationIgnored private var stalled = 0

    init(settings: AppSettings = .shared, access: @escaping () -> MicAccess = { .current }, devices: @escaping () -> InputDevices = InputDevices.current,
         makeCapture: @escaping (String?) -> AudioSource = { MicrophoneCapture(deviceUID: $0, fallsBack: false) }, reciting: @escaping () -> Bool = { RecitationSession.isActive }) {
        self.settings = settings
        readAccess = access; readDevices = devices; self.makeCapture = makeCapture; isReciting = reciting
        self.access = access()
        self.devices = devices()
    }

    func tick(visible: Bool) async {
        let newAccess = readAccess(), busy = isReciting()
        if access != newAccess { access = newAccess }
        if reciting != busy { reciting = busy }
        if ticks % 10 == 0 { let d = readDevices(); if d != devices { devices = d } }
        ticks += 1

        let chosen = devices.all.first { $0.uid == settings.inputDeviceUID }
        let want = visible && access == .authorized && !reciting ? devices.effective(settings.inputDeviceUID).map { "\($0.uid)|\(chosen != nil)" } : nil
        if want != target { stop(); target = want }
        guard want != nil, !failed else { return }

        guard let capture else {
            let new = makeCapture(chosen?.uid)
            do { try await new.start() } catch { failed = true; return }  // retried when the device or visibility changes
            if Task.isCancelled || target != want { new.stop() } else { self.capture = new }
            return
        }
        let now = capture.snapshot()
        if now.totalAppended > total {
            level.add(now.samples.suffix(min(1600, now.totalAppended - total)))
            total = now.totalAppended
            stalled = 0
        } else {
            stalled += 1
            if stalled >= 10 { level.add([Float]()) }  // a second with nothing: that is no signal
            // The engine stopped under us (device reconfigured): reopen. The level stays, so "No signal" is not announced again.
            if stalled >= 50 { capture.stop(); self.capture = nil; total = 0; stalled = 0 }
        }
    }

    func stop() {
        capture?.stop()
        capture = nil
        target = nil
        total = 0
        stalled = 0
        failed = false
        level = MicLevel()
    }
}
