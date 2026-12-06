import XCTest
@testable import Quran

/// A mic that never touches hardware: each snapshot adds 100 ms of a sine at `amplitude`.
nonisolated final class ToneSource: AudioSource, @unchecked Sendable {
    var amplitude: Float, fails = false, silent = false
    private(set) var starts = 0, stops = 0
    private var total = 0
    init(amplitude: Float = 0.1) { self.amplitude = amplitude }
    func start() async throws { if fails { throw MicrophoneCaptureError.noInput }; starts += 1 }
    func stop() { stops += 1 }
    func snapshot() -> (samples: [Float], totalAppended: Int) {
        if !silent { total += 1600 }
        return ((0..<1600).map { amplitude * sin(Float($0) * 0.2) }, total)
    }
}

/// Settings > Audio and model (#49).
@MainActor
final class AudioPaneTests: XCTestCase {
    private func verdict(_ amplitude: Float, blocks: Int = MicLevel.settle) -> MicVerdict {
        var level = MicLevel()
        for _ in 0..<blocks { level.add((0..<1600).map { amplitude * sin(Float($0) * 0.2) }) }
        return level.verdict
    }

    func testVerdicts() {
        XCTAssertEqual(verdict(0.1, blocks: MicLevel.settle - 1), .listening)
        XCTAssertEqual(verdict(0), .noSignal)
        XCTAssertEqual(verdict(0.003), .tooQuiet)
        XCTAssertEqual(verdict(0.1), .good)
        XCTAssertEqual(verdict(0.8), .tooLoud)
        XCTAssertEqual(verdict(1.2), .tooLoud)
    }

    func testAPauseAfterSpeechStaysGoodAndTheBarsFall() {
        var level = MicLevel()
        for i in 0..<20 { level.add((0..<1600).map { (i < 10 ? 0.1 : 0) * sin(Float($0) * 0.2) }) }
        XCTAssertEqual(level.verdict, .good)
        XCTAssertEqual(level.fraction, 0)
    }

    private let builtIn = InputDevice(id: 2, uid: "in", name: "Built-in"), usb = InputDevice(id: 1, uid: "usb", name: "USB")

    func testEffectiveDeviceFallsBackToTheDefault() {
        let d = InputDevices(all: [usb, builtIn], systemDefault: builtIn)
        XCTAssertEqual(d.effective("usb"), usb)
        XCTAssertEqual(d.effective("gone"), builtIn)
        XCTAssertEqual(d.effective(nil), builtIn)
    }

    #if os(macOS)
    func testOnlyARecitationFallsBackToTheDefaultMic() {
        func opened(wants: Bool = true, fallsBack: Bool, chosen: Bool?) -> [String] {
            var log: [String] = []
            let pick: (() throws -> Void)? = chosen.map { works in { log.append("chosen"); if !works { throw MicrophoneCaptureError.noInput } } }
            do { try MicrophoneCapture.open(wantsChosen: wants, fallsBack: fallsBack, chosen: pick, systemDefault: { log.append("default") }) }
            catch { log.append("failed") }
            return log
        }
        XCTAssertEqual(opened(wants: false, fallsBack: false, chosen: nil), ["default"])
        XCTAssertEqual(opened(fallsBack: true, chosen: true), ["chosen"])
        XCTAssertEqual(opened(fallsBack: true, chosen: false), ["chosen", "default"])
        XCTAssertEqual(opened(fallsBack: true, chosen: nil), ["default"])
        XCTAssertEqual(opened(fallsBack: false, chosen: false), ["chosen", "failed"])
        XCTAssertEqual(opened(fallsBack: false, chosen: nil), ["failed"])
    }
    #endif

    func testVerdictWordsFollowTheLanguage() {
        XCTAssertEqual(AudioPane.title(.good, language: .english), "Good level")
        XCTAssertEqual(AudioPane.title(.good, language: .arabic), "المستوى جيد")
    }

    #if os(macOS)
    /// Reads the real device list (listing opens no mic and asks no permission).
    func testRealDeviceListIsWellFormed() {
        let d = InputDevices.current()
        XCTAssertEqual(Set(d.all.map(\.uid)).count, d.all.count)
        for m in d.all { XCTAssertFalse(m.uid.isEmpty); XCTAssertFalse(m.name.isEmpty); XCTAssertGreaterThan(InputDevices.sampleRate(m.id) ?? 0, 0) }
        if let def = d.systemDefault { XCTAssertFalse(def.name.isEmpty) }
    }

    #endif

    private final class World { var access = MicAccess.authorized; var reciting = false; var made: [String?] = []; var sources: [ToneSource] = []; var fails = false, silent = false }

    private func meter(_ world: World, settings: AppSettings) -> MicMeter {
        let devices = InputDevices(all: [usb, builtIn], systemDefault: builtIn)
        return MicMeter(settings: settings, access: { world.access }, devices: { devices },
                        makeCapture: { uid in world.made.append(uid); let s = ToneSource(); s.fails = world.fails; s.silent = world.silent; world.sources.append(s); return s },
                        reciting: { world.reciting })
    }

    private func settings() throws -> AppSettings { AppSettings(defaults: try XCTUnwrap(UserDefaults(suiteName: "audio-\(UUID().uuidString)"))) }

    func testMicOpensOnlyWhenVisibleAllowedAndNotReciting() async throws {
        let world = World(), m = meter(world, settings: try settings())
        await m.tick(visible: false)
        world.access = .notDetermined; await m.tick(visible: true)
        world.access = .denied; await m.tick(visible: true)
        world.access = .authorized; world.reciting = true; await m.tick(visible: true)
        XCTAssertTrue(world.made.isEmpty)
        world.reciting = false
        for _ in 0..<15 { await m.tick(visible: true) }
        XCTAssertEqual(world.made, [nil])
        XCTAssertEqual(m.level.verdict, .good)
        await m.tick(visible: false)
        XCTAssertEqual(world.sources[0].stops, 1)
        XCTAssertEqual(m.level.verdict, .listening)
    }

    func testChoosingAnotherDeviceReopens() async throws {
        let world = World(), s = try settings(), m = meter(world, settings: s)
        await m.tick(visible: true)
        s.inputDeviceUID = "usb"
        await m.tick(visible: true)
        XCTAssertEqual(world.made, [nil, "usb"])
        XCTAssertEqual(world.sources[0].stops, 1)
        m.stop()
        XCTAssertEqual(world.sources[1].stops, 1)
    }

    func testAFailedMicIsNotHammered() async throws {
        let world = World(), m = meter(world, settings: try settings())
        world.fails = true
        for _ in 0..<5 { await m.tick(visible: true) }
        XCTAssertTrue(m.failed)
        XCTAssertEqual(world.made.count, 1)
    }

    func testAMicThatGoesSilentReadsNoSignalThenReopens() async throws {
        let world = World(), m = meter(world, settings: try settings())
        for _ in 0..<3 { await m.tick(visible: true) }
        world.sources[0].silent = true
        world.silent = true  // the reopened one delivers nothing either
        for _ in 0..<45 { await m.tick(visible: true) }
        XCTAssertEqual(m.level.verdict, .noSignal)
        for _ in 0..<60 {
            await m.tick(visible: true)
            XCTAssertEqual(m.level.verdict, .noSignal, "a reopen must not go back to Listening and announce No signal again (#170)")
        }
        XCTAssertGreaterThanOrEqual(world.made.count, 2)
    }

    func testModelSizeIsReadThroughTheBundle() throws {
        try XCTSkipIf(CausalWhisperModel.bundledURL == nil, "model not in this checkout")
        XCTAssertGreaterThan(try XCTUnwrap(CausalWhisperModel.bundledSize), 500_000_000)
    }
}
