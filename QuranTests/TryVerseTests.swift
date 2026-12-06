import XCTest
import SwiftUI
@testable import Quran

/// "Try it on a verse" (#45): who has the microphone, the phases of a read, and the pictures of the pane.
@MainActor
final class TryVerseTests: XCTestCase {
    private struct Busy: Error {}
    /// A microphone that fails, or one that never finishes starting (the test then drives the bar itself).
    private final class StubAudio: AudioSource, @unchecked Sendable {
        let fails: Bool
        init(fails: Bool = false) { self.fails = fails }
        func start() async throws {
            if fails { throw Busy() }
            try await Task.sleep(for: .seconds(600))
        }
        func stop() {}
        func snapshot() -> (samples: [Float], totalAppended: Int) { ([], 0) }
    }

    private func make(_ mic: MicUse, audio: @escaping () -> AudioSource = { StubAudio() }) -> TryVerse {
        TryVerse(mic: mic, makeSession: { bar in
            RecitationSession(audio: audio(), barState: bar, recordingFolder: { nil },
                              loadModels: { { fatalError("the mic never starts") } }, releaseModels: {})
        })
    }

    /// Al-Fatiha: verses 1 and 2 said, then a hint on the next word.
    private func fatiha(hint: Bool) -> TrackerSnapshot {
        var t = RecitationTracker(reference: Q.reference)
        let from = Q.flat(1, 2)  // past the basmala, which opens many places
        t.asr(ASRUpdate(windowID: 0, windowStart: 0, final: (0..<12).map { word(Q.text(from + $0), 1 + $0) }, tentative: []))
        t.clock(40 * blockSamples)
        t.asr(ASRUpdate(windowID: 0, windowStart: 0, final: [], tentative: []))
        if hint, let cursor = t.snapshot.cursor { t.hint(cursor) }
        return t.snapshot
    }

    func testRefusedWhileAReadingWindowHasTheMicrophone() {
        let mic = MicUse(), reading = RecitationBarState()
        let other = RecitationBarState()
        mic.register(reading)
        mic.register(other)  // a second window opened later must not hide the first one's recording
        reading.beginPreparing()
        let test = make(mic)
        XCTAssertFalse(test.start())
        XCTAssertFalse(mic.testBusy)
        reading.endRecording()
        XCTAssertTrue(test.start())
        XCTAssertTrue(mic.testBusy)
        test.cancel()
    }

    /// Back while the session is still starting: the mic stays taken until that session is over.
    func testACancelledSessionHoldsTheMicrophoneUntilItEnds() async throws {
        let mic = MicUse(), test = make(mic)
        test.start()
        test.cancel()
        XCTAssertTrue(mic.testBusy)
        XCTAssertFalse(make(mic).start())
        try await drained(mic)
        XCTAssertTrue(test.start())
        test.cancel()
        try await drained(mic)
    }

    private func drained(_ mic: MicUse) async throws {
        for _ in 0..<1200 where mic.testBusy { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertFalse(mic.testBusy)
    }

    func testPhasesAndHeldMicrophone() {
        let mic = MicUse(), test = make(mic)
        test.start()
        XCTAssertEqual(test.phase, .starting)
        test.done()
        XCTAssertEqual(test.phase, .starting, "Done only ends a read that is listening")
        test.bar.startRecording()
        XCTAssertEqual(test.phase, .listening)
        test.done()
        XCTAssertEqual(test.phase, .finishing)
        XCTAssertTrue(mic.testBusy, "until the last words are in")
        test.cancel()
    }

    /// #167: while the test has the mic, saved audio is refused, and the reading window is told why.
    func testPlaybackIsRefusedWhileTheTestHasTheMicrophone() {
        let mic = MicUse(), test = make(mic)
        let requester = RecitationBarState(), other = RecitationBarState()
        mic.register(requester)
        mic.register(other)
        XCTAssertFalse(mic.refusePlayback(in: requester))
        XCTAssertNil(requester.startFailure)
        test.start()
        XCTAssertTrue(mic.refusePlayback(in: requester))
        XCTAssertEqual(requester.startFailure, .testRunning)
        XCTAssertNil(other.startFailure)
        test.cancel()
    }

    func testBlockedRetryAnnouncesTheFailureAndNextStep() {
        let failure = StartFailure.micFailed
        XCTAssertEqual(failure.announcement(in: .english, retryBlocked: true),
                       failure.announcement(in: .english) + " Finish your recitation first")
    }

    func testAFailedStartFreesTheMicrophone() async throws {
        let mic = MicUse(), test = make(mic, audio: { StubAudio(fails: true) })
        test.start()
        for _ in 0..<200 where test.phase == .starting { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertEqual(test.phase, .failed(.micFailed))
        try await drained(mic)
    }

    func testHintsAreCountedApartFromMistakes() {
        let test = make(MicUse())
        test.start()
        XCTAssertNil(test.score)
        test.bar.startRecording()
        test.bar.tracking = fatiha(hint: true)
        XCTAssertEqual(test.score?.hints, 1)
        XCTAssertEqual(test.score?.mistakes, 0)
        XCTAssertLessThan(try XCTUnwrap(test.score?.percent), 100)
        test.cancel()
    }

    /// The real session and model on silence: a read ends in a result, and the History hook is the test's own.
    func testASilentReadEndsInAResult() async throws {
        try XCTSkipIf(Bundle.main.url(forResource: "ggml-quran-ep3-q5_1", withExtension: "bin") == nil, "no model")
        let mic = MicUse()
        let test = TryVerse(mic: mic, makeSession: { RecitationSession(audio: FileAudioSource(samples: [Float](repeating: 0, count: 32_000)), barState: $0, recordingFolder: { nil }) })
        test.start()
        for _ in 0..<1200 where test.phase == .starting { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertEqual(test.phase, .listening)
        test.done()
        for _ in 0..<1200 where test.phase == .finishing { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertEqual(test.phase, .result)
        XCTAssertNil(test.score)
        XCTAssertFalse(mic.testBusy)
    }

    /// The enlarged page: every line of Al-Fatiha stays inside the pane, and fills its width or height.
    func testEveryLineFitsThePane() async throws {
        let loaded = await PageScenes.request(page: 1, priority: .userInitiated).value
        let scene = try XCTUnwrap(loaded)
        for size in [CGSize(width: 513, height: 390), CGSize(width: 513, height: 200), CGSize(width: 300, height: 500)] {
            let f = TryVerseView.pageFrame(scene, in: size)
            let geo = PageGeometry(scene: scene, art: PageScenes.art, page: 1, opener: true, align: .xMid, size: f.size, scale: 2)
            let ink = scene.ops.indices.filter { scene.ops[$0].line != nil }
                .reduce(CGRect.null) { box, i in box.union(scene.bbox(i..<i + 1) { geo.transform(of: $0, in: scene) }) }
                .applying(try XCTUnwrap(geo.content).transform).offsetBy(dx: f.minX, dy: f.minY)
            XCTAssertTrue(CGRect(origin: .zero, size: size).insetBy(dx: -1, dy: -1).contains(ink), "\(size) \(ink)")
            XCTAssertTrue(ink.width > size.width - 3 || ink.height > size.height - 11, "\(size) \(ink)")
        }
    }

    #if os(macOS)
    func testStartPageHiddenSwitchReflectsTheSetting() throws {
        let suite = "TryVerseTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettings(defaults: defaults)
        let pane = RecitationPane(settings: settings, mic: MicUse())
            .environment(\.locale, AppLanguage.english.locale)
            .frame(width: 490)
            .background(Theme.background)

        func picture() throws -> NSBitmapImageRep {
            NSBitmapImageRep(cgImage: try XCTUnwrap(ImageRenderer(content: pane).cgImage))
        }
        /// Pixels that clearly differ: a re-render of the same state is not byte for byte.
        func changed(_ a: NSBitmapImageRep, _ b: NSBitmapImageRep) -> Int {
            var n = 0
            for y in 0..<min(a.pixelsHigh, b.pixelsHigh) {
                for x in 0..<min(a.pixelsWide, b.pixelsWide) {
                    guard let p = a.colorAt(x: x, y: y), let q = b.colorAt(x: x, y: y) else { continue }
                    if abs(p.redComponent - q.redComponent) + abs(p.greenComponent - q.greenComponent) + abs(p.blueComponent - q.blueComponent) > 0.1 { n += 1 }
                }
            }
            return n
        }

        XCTAssertTrue(settings.startPageHidden)
        let on = try picture()
        settings.startPageHidden = false
        XCTAssertGreaterThan(changed(on, try picture()), 100)
        settings.startPageHidden = true
        XCTAssertLessThan(changed(on, try picture()), 20)

        for key in ["Start with the page hidden", "From your next recitation"] {
            XCTAssertEqual(String(localized: String.LocalizationValue(key), bundle: AppLanguage.english.bundle), key)
            let arabic = String(localized: String.LocalizationValue(key), bundle: AppLanguage.arabic.bundle)
            XCTAssertFalse(arabic.isEmpty)
            XCTAssertNotEqual(arabic, key)
        }
    }

    /// Review pictures, English and Arabic; written only when QURAN_SHOT_DIR is set. The window is never shown.
    func testPictures() async throws {
        guard let dir = ProcessInfo.processInfo.environment["QURAN_SHOT_DIR"] else { throw XCTSkip("QURAN_SHOT_DIR not set") }
        _ = await PageScenes.request(page: 1, priority: .userInitiated).value
        for language in AppLanguage.allCases {
            for state in ["entry", "listening", "result", "failed"] {
                // The result needs a session that really ends: the model on silence, then the fake read is drawn over it.
                let test = state == "result"
                    ? TryVerse(mic: MicUse(), makeSession: { RecitationSession(audio: FileAudioSource(samples: [Float](repeating: 0, count: 32_000)), barState: $0, recordingFolder: { nil }) })
                    : make(MicUse(), audio: { StubAudio(fails: state == "failed") })
                if state != "entry" { test.start() }
                if state == "failed" { for _ in 0..<200 where test.phase == .starting { try await Task.sleep(for: .milliseconds(50)) } }
                if state == "listening" { test.bar.startRecording(); test.bar.tracking = fatiha(hint: true) }
                if state == "result" {
                    for _ in 0..<1200 where test.phase == .starting { try await Task.sleep(for: .milliseconds(50)) }
                    test.done()
                    for _ in 0..<1200 where test.phase == .finishing { try await Task.sleep(for: .milliseconds(50)) }
                    try await Task.sleep(for: .milliseconds(300))
                    test.bar.tracking = fatiha(hint: true)
                }
                let size = CGSize(width: 569, height: 540)
                let content = Group {
                    if state == "entry" { RecitationPane().padding(.horizontal, 40).padding(.vertical, 36) }
                    else { TryVerseView(test: test, onBack: {}) }
                }
                let root = content.environment(\.locale, language.locale).environment(\.layoutDirection, language.layoutDirection)
                    .frame(width: size.width, height: size.height, alignment: .topLeading).background(Theme.background).preferredColorScheme(.dark)
                let host = NSHostingView(rootView: root)
                host.frame = NSRect(origin: .zero, size: size)
                let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
                window.contentView = host
                for _ in 0..<10 { host.layoutSubtreeIfNeeded(); try await Task.sleep(for: .milliseconds(100)) }
                let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: rep)
                try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
                try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: dir).appendingPathComponent("try-\(state)-\(language.rawValue).png"))
                test.cancel()
            }
        }
    }
    #endif
}
