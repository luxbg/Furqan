import AVFoundation
#if os(iOS)
import UIKit
#endif

/// Taps the chosen input device (the system default unless one is picked in Settings), converts whatever native format the
/// device gives (typically 44.1/48kHz) to 16kHz mono Float32, and keeps a
/// rolling 30-second window of samples that RecitationSession reads the new
/// ones from, rather than growing the buffer for the whole session.
nonisolated final class MicrophoneCapture {
    #if os(iOS)
    /// iOS (#60): set by `RecitationSession`; fired once when a call, headset change, media reset or backgrounding ends the capture.
    var onInterrupt: (@Sendable (AudioInterruption) -> Void)?
    private var interruptions: InterruptionGuard?
    #endif
    private var engine = AVAudioEngine()
    private let deviceUID: String?
    private let fallsBack: Bool
    private var converter: AVAudioConverter?
    private var monoFormat: AVAudioFormat?
    private let targetFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!
    private let maxSamples = 16_000 * 30

    private let queue = DispatchQueue(label: "MicrophoneCapture.buffer")
    private var buffer: [Float] = []
    /// Samples ever appended since `start` (monotonic; buffer is capped).
    private var totalAppended = 0

    /// `deviceUID` nil: the system default. A chosen device that is missing or fails also ends on the default, unless
    /// `fallsBack` is false (the Audio pane's meter must not measure another mic under the chosen one's name).
    init(deviceUID: String? = UserDefaults.standard.string(forKey: "inputDeviceUID"), fallsBack: Bool = true) {
        self.deviceUID = deviceUID
        self.fallsBack = fallsBack
    }

    /// Must request/confirm mic authorization *before* touching
    /// `engine.inputNode` - reading its format (let alone installing a tap
    /// on it) while authorization is still `.notDetermined` gets back an
    /// invalid (0-channel) format on macOS, and `installTap` with an
    /// invalid format throws an uncaught Objective-C exception that
    /// crashes the process outright, with no dialog and nothing in the UI.
    /// `@concurrent`: bringing the engine up takes a moment, and the Audio pane's meter calls this from the main actor (#170).
    @concurrent func start() async throws {
        try await requestAuthorizationIfNeeded()
        #if os(macOS)
        let device = InputDevices.current().all.first { $0.uid == deviceUID }
        try Self.open(wantsChosen: deviceUID != nil, fallsBack: fallsBack, chosen: device.map { device in {
            guard self.select(device) else { throw MicrophoneCaptureError.noInput }
            try self.run()
        } }, systemDefault: {
            if device != nil {
                self.engine.inputNode.removeTap(onBus: 0)
                self.engine = AVAudioEngine()
            }
            try self.run()
        })
        #else
        // The audio session before the engine: its input format is only valid once the session is active.
        let session = try Self.activateSession()
        let port = session.availableInputs?.first { $0.uid == deviceUID }
        try Self.open(wantsChosen: deviceUID != nil, fallsBack: fallsBack, chosen: port.map { port in {
            try session.setPreferredInput(port)
            try self.run()
        } }, systemDefault: {
            if port != nil {   // the chosen input failed after `run` installed its tap: start over on a fresh engine
                self.engine.inputNode.removeTap(onBus: 0)
                self.engine = AVAudioEngine()
            }
            try? session.setPreferredInput(nil)   // the preference is the shared session's: do not keep an earlier headset
            try self.run()
        })
        let onInterrupt: @Sendable (AudioInterruption) -> Void = { [weak self] reason in self?.onInterrupt?(reason) }
        interruptions = InterruptionGuard(source: SystemAudioEvents(engine: engine, route: Self.inputUIDs()), onInterrupt: onInterrupt)
        await MainActor.run { UIApplication.shared.isIdleTimerDisabled = true }   // the screen must not sleep mid-recitation
        #endif
    }

    #if os(iOS)
    /// `.playAndRecord`: one category for reciting and for 'Hear it' / recordings, so no switch (and no click) between them.
    /// `.defaultToSpeaker`: without it playAndRecord plays through the earpiece. `.allowBluetoothHFP`: a headset mic is a valid
    /// input (it is HFP, 16 kHz, which the ASR takes natively). Mode stays `.default`: no voice processing, which hurts the ASR.
    static func configureSession() -> AVAudioSession {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetoothHFP])
        return session
    }

    static func activateSession() throws -> AVAudioSession {
        let session = configureSession()
        try session.setActive(true)
        // Vibration is silent while recording unless asked for. This also lets system sounds through, so only when wanted.
        try? session.setAllowHapticsAndSystemSoundsDuringRecording(UserDefaults.standard.bool(forKey: "mistakeVibrate"))
        return session
    }

    static func inputUIDs() -> [String] { AVAudioSession.sharedInstance().currentRoute.inputs.map(\.uid) }
    #endif

    /// Which input opens: the chosen one (`chosen` is nil while it is not connected), else the system default when allowed.
    static func open(wantsChosen: Bool, fallsBack: Bool, chosen: (() throws -> Void)?, systemDefault: () throws -> Void) throws {
        guard wantsChosen else { return try systemDefault() }
        do {
            guard let chosen else { throw MicrophoneCaptureError.noInput }
            try chosen()
        } catch {
            guard fallsBack else { throw error }
            print("chosen microphone unavailable, using the default: \(error)")
            try systemDefault()
        }
    }

    #if os(macOS)
    /// Points a fresh engine at `device`. False if the engine does not take it, or still reports another sample rate:
    /// `installTap` with a stale format raises an Objective-C exception nothing here can catch.
    private func select(_ device: InputDevice) -> Bool {
        guard let unit = engine.inputNode.audioUnit else { return false }
        var id = device.id
        guard AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &id, UInt32(MemoryLayout.size(ofValue: id))) == noErr
        else { return false }
        return engine.inputNode.inputFormat(forBus: 0).sampleRate == InputDevices.sampleRate(device.id)
    }
    #endif

    private func run() throws {
        let input = engine.inputNode
        let inputFormat = input.inputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else { throw MicrophoneCaptureError.noInput }  // no mic at all: installTap would crash
        // AVAudioConverter can't downmix arbitrary channel counts (e.g. a
        // 16-channel BlackHole device), so channels are mixed to mono by
        // hand in `consume` and the converter only resamples mono -> 16 kHz.
        monoFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32, sampleRate: inputFormat.sampleRate, channels: 1, interleaved: false
        )
        converter = monoFormat.flatMap { AVAudioConverter(from: $0, to: targetFormat) }

        input.installTap(onBus: 0, bufferSize: 4096, format: inputFormat) { [weak self] pcmBuffer, _ in
            self?.consume(pcmBuffer, inputFormat: inputFormat)
        }
        engine.prepare()
        try engine.start()
    }

    /// Explicitly `@MainActor`: the system permission sheet only attaches
    /// and appears when this is requested from the main thread. Called
    /// from `start()`, which normally runs on a background `Task` - off
    /// the main thread, `requestAccess` can return `false` immediately
    /// with no dialog shown at all.
    @MainActor
    private func requestAuthorizationIfNeeded() async throws {
        #if os(iOS)
        switch AVAudioApplication.shared.recordPermission {
        case .granted: return
        case .undetermined:
            guard await AVAudioApplication.requestRecordPermission() else { throw MicrophoneCaptureError.permissionDenied }
        default: throw MicrophoneCaptureError.permissionDenied   // denied; iOS has no separate "restricted" for the mic
        }
        #else
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            return
        case .notDetermined:
            guard await AVCaptureDevice.requestAccess(for: .audio) else {
                throw MicrophoneCaptureError.permissionDenied
            }
        case .restricted:
            throw MicrophoneCaptureError.restricted   // a device policy: System Settings cannot change it
        case .denied:
            throw MicrophoneCaptureError.permissionDenied
        @unknown default:
            throw MicrophoneCaptureError.permissionDenied
        }
        #endif
    }

    func stop() {
        #if os(iOS)
        interruptions?.stop(); interruptions = nil
        Task { @MainActor in UIApplication.shared.isIdleTimerDisabled = false }
        #endif
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        #if os(iOS)
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)   // lets other apps' audio resume
        #endif
        converter = nil
        monoFormat = nil
        queue.sync { buffer.removeAll(); totalAppended = 0 }
    }

    /// Snapshot of the current rolling window, oldest sample first.
    func snapshot() -> (samples: [Float], totalAppended: Int) {
        queue.sync { (buffer, totalAppended) }
    }

    /// Mixes any channel count down to mono. Only channels carrying
    /// signal contribute (virtual devices like BlackHole 16ch often put
    /// audio on just a pair of channels - a plain average over all 16
    /// would attenuate it ~8x): channels within 10% of the loudest
    /// channel's RMS are averaged, silent ones ignored.
    static func mixToMono(_ buffer: AVAudioPCMBuffer) -> [Float]? {
        guard let data = buffer.floatChannelData else { return nil }
        let channels = Int(buffer.format.channelCount)
        let frames = Int(buffer.frameLength)
        guard channels > 0, frames > 0 else { return nil }
        let interleaved = buffer.format.isInterleaved
        @inline(__always) func sample(_ ch: Int, _ i: Int) -> Float {
            interleaved ? data[0][i * channels + ch] : data[ch][i]
        }
        if channels == 1 { return (0..<frames).map { sample(0, $0) } }

        var energy = [Float](repeating: 0, count: channels)
        for ch in 0..<channels {
            var sum: Float = 0
            for i in 0..<frames { let v = sample(ch, i); sum += v * v }
            energy[ch] = sum
        }
        let peak = energy.max() ?? 0
        let threshold = peak * 0.01 // 10% in amplitude = 1% in energy
        let active = (0..<channels).filter { peak > 0 && energy[$0] >= threshold }
        guard !active.isEmpty else { return [Float](repeating: 0, count: frames) }
        let scale = 1 / Float(active.count)
        return (0..<frames).map { i in active.reduce(Float(0)) { $0 + sample($1, i) } * scale }
    }

    private func consume(_ pcmBuffer: AVAudioPCMBuffer, inputFormat: AVAudioFormat) {
        guard let converter, let monoFormat,
              let mono = Self.mixToMono(pcmBuffer),
              let monoBuffer = AVAudioPCMBuffer(pcmFormat: monoFormat, frameCapacity: AVAudioFrameCount(mono.count)),
              let monoData = monoBuffer.floatChannelData
        else { return }
        monoBuffer.frameLength = AVAudioFrameCount(mono.count)
        mono.withUnsafeBufferPointer { monoData[0].update(from: $0.baseAddress!, count: mono.count) }

        let outCapacity = AVAudioFrameCount(targetFormat.sampleRate * Double(monoBuffer.frameLength) / inputFormat.sampleRate) + 16
        guard let outBuffer = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: outCapacity) else { return }

        var error: NSError?
        var consumed = false
        converter.convert(to: outBuffer, error: &error) { _, inputStatus in
            if consumed {
                inputStatus.pointee = .noDataNow
                return nil
            }
            consumed = true
            inputStatus.pointee = .haveData
            return monoBuffer
        }
        guard error == nil, let channelData = outBuffer.floatChannelData else { return }

        let samples = Array(UnsafeBufferPointer(start: channelData[0], count: Int(outBuffer.frameLength)))
        queue.sync {
            buffer.append(contentsOf: samples)
            totalAppended += samples.count
            if buffer.count > maxSamples {
                buffer.removeFirst(buffer.count - maxSamples)
            }
        }
    }
}
#if os(iOS)
extension MicrophoneCapture: InterruptibleAudio {}
#endif

enum MicrophoneCaptureError: Error {
    case permissionDenied
    case restricted
    case noInput
}
