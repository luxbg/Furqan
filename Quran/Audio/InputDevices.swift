#if os(macOS)
import CoreAudio
#else
import AVFoundation
#endif

nonisolated struct InputDevice: Equatable, Sendable {
    #if os(macOS)
    var id: AudioDeviceID
    #else
    var id: UInt32
    #endif
    /// Core Audio's persistent id: what `AppSettings.inputDeviceUID` stores.
    var uid: String
    var name: String
}

/// The Mac's microphones, read from Core Audio (reading them neither opens a mic nor asks for permission).
nonisolated struct InputDevices: Equatable, Sendable {
    var all: [InputDevice] = []
    var systemDefault: InputDevice?

    /// The device a recitation will use: the chosen one while it is connected, else the system default.
    func effective(_ chosen: String?) -> InputDevice? { all.first { $0.uid == chosen } ?? systemDefault }

    #if os(macOS)
    static func current() -> InputDevices {
        let ids: [AudioDeviceID] = array(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDevices)
        let all = ids.compactMap(device)
        let def: [AudioDeviceID] = array(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultInputDevice)
        return InputDevices(all: all, systemDefault: def.first.flatMap { id in all.first { $0.id == id } ?? device(id) })
    }

    static func sampleRate(_ id: AudioDeviceID) -> Double? { array(id, kAudioDevicePropertyNominalSampleRate).first }

    /// nil for output-only, hidden and AVAudioEngine's own private aggregate devices.
    private static func device(_ id: AudioDeviceID) -> InputDevice? {
        let streams: [AudioStreamID] = array(id, kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeInput)
        let hidden: [UInt32] = array(id, kAudioDevicePropertyIsHidden)
        guard !streams.isEmpty, hidden.first != 1, let uid = string(id, kAudioDevicePropertyDeviceUID),
              !uid.hasPrefix("CADefaultDeviceAggregate"), let name = string(id, kAudioObjectPropertyName) else { return nil }
        return InputDevice(id: id, uid: uid, name: name)
    }

    private static func address(_ selector: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    /// A property that is a plain array of `T` (a single value is an array of one); empty on any error.
    private static func array<T: BitwiseCopyable>(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector,
                                                  scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> [T] {
        var a = address(selector, scope), size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &a, 0, nil, &size) == noErr, size > 0 else { return [] }
        let count = Int(size) / MemoryLayout<T>.stride
        return [T](unsafeUninitializedCapacity: count) { buffer, filled in
            let status = AudioObjectGetPropertyData(id, &a, 0, nil, &size, UnsafeMutableRawPointer(buffer.baseAddress!))
            filled = status == noErr ? Int(size) / MemoryLayout<T>.stride : 0
        }
    }

    private static func string(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var a = address(selector, kAudioObjectPropertyScopeGlobal), size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        var value: Unmanaged<CFString>?
        guard AudioObjectGetPropertyData(id, &a, 0, nil, &size, &value) == noErr else { return nil }
        return value?.takeRetainedValue() as String?
    }
    #else
    /// The session's available inputs (#60); `id` is unused. The category is set first: with the default one iOS lists no Bluetooth mics.
    static func current() -> InputDevices {
        let session = MicrophoneCapture.configureSession()
        func device(_ port: AVAudioSessionPortDescription) -> InputDevice { InputDevice(id: 0, uid: port.uid, name: port.portName) }
        return InputDevices(all: (session.availableInputs ?? []).map(device), systemDefault: session.currentRoute.inputs.first.map(device))
    }
    #endif
}
