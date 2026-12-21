import AVFoundation
#if os(macOS)
import CoreAudio
#else
import UIKit
#endif

/// The sounds in the bundle (`mistake-<case>.wav`, made by `scripts/mistake_sounds.py`), in the order Settings lists them.
nonisolated enum MistakeSound: String, CaseIterable {
    case glass, crystal, echo, bamboo, pebble, stepDown, heartbeat
    var url: URL? { Bundle.main.url(forResource: "mistake-\(rawValue)", withExtension: "wav") }
}

/// When to alert: a word the tracker has committed as wrong, or one that stayed red (live) across two updates, once each.
/// A live red seen once can still clear; seen twice it is a mistake, and waiting for the commit made the sound late.
nonisolated struct MistakeAlertGate {
    private var seen: Set<Int> = []
    private var live: Set<Int> = []

    /// True when `snapshot` holds a mistake not seen before. Hint words count as mistakes in the score but make no sound, and neither
    /// do words the reciter already marked correct (`corrected`); those count as seen, so an Undo later stays silent too.
    mutating func fires(_ snapshot: TrackerSnapshot, corrected: Set<Int> = []) -> Bool {
        let now = Set(snapshot.statuses.filter { $0.value == .mistakeLive }.keys)
        let new = snapshot.committed.mistakeWords.union(now.intersection(live)).subtracting(seen)
        live = now
        seen.formUnion(new)
        return snapshot.phase != .finished && new.contains { snapshot.statuses[$0] != .hinted && !corrected.contains($0) }
    }
}

/// Plays the chosen sound and, on the iPhone, vibrates.
@MainActor
final class MistakeAlert {
    static let shared = MistakeAlert()
    private var player: AVAudioPlayer?

    func fire(_ settings: AppSettings = .shared) {
        guard !RecordingStore.underTest else { return }
        #if os(iOS)
        // Re-applied here: the setting can change after the session started (see `MicrophoneCapture.activateSession`).
        try? AVAudioSession.sharedInstance().setAllowHapticsAndSystemSoundsDuringRecording(settings.mistakeVibrate)
        if settings.mistakeVibrate { UINotificationFeedbackGenerator().notificationOccurred(.warning) }
        #endif
        guard settings.mistakeSoundOn, !settings.mistakeHeadphonesOnly || Self.headphones else { return }
        play(settings.mistakeSound, volume: settings.mistakeVolume)
    }

    /// Also the preview in Settings.
    func play(_ sound: MistakeSound, volume: Double) {
        guard !RecordingStore.underTest, let url = sound.url else { return }
        #if os(iOS)
        // A preview takes the recitation's own category, so it sounds like the real one. Never touch it under a live mic.
        if !RecitationSession.isActive { _ = MicrophoneCapture.configureSession() }
        #endif
        player = try? AVAudioPlayer(contentsOf: url)
        player?.volume = Float(volume)
        player?.play()
    }

    /// shortcut: a Bluetooth or USB speaker counts as headphones, its type does not tell them apart.
    static var headphones: Bool {
        #if os(iOS)
        let private_: [AVAudioSession.Port] = [.headphones, .bluetoothA2DP, .bluetoothHFP, .bluetoothLE, .usbAudio]
        return AVAudioSession.sharedInstance().currentRoute.outputs.contains { private_.contains($0.portType) }
        #else
        func read(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> UInt32? {
            var address = AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
            var value: UInt32 = 0, size = UInt32(MemoryLayout<UInt32>.size)
            return AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr ? value : nil
        }
        guard let device = read(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultOutputDevice) else { return false }
        switch read(device, kAudioDevicePropertyTransportType) {
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE, kAudioDeviceTransportTypeUSB: return true
        case kAudioDeviceTransportTypeBuiltIn: return read(device, kAudioDevicePropertyDataSource, kAudioDevicePropertyScopeOutput) == 0x6864_706E  // 'hdpn'
        default: return false
        }
        #endif
    }
}
