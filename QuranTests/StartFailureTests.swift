import XCTest
@testable import Quran

/// Where each way of failing to start a recitation ends up (#51): the bar goes back to idle and carries the reason for the toast.
@MainActor
final class StartFailureTests: XCTestCase {
    private struct Busy: Error {}
    private final class FailingAudio: AudioSource, @unchecked Sendable {
        let error: Error
        init(_ error: Error) { self.error = error }
        func start() async throws { throw error }
        func stop() {}
        func snapshot() -> (samples: [Float], totalAppended: Int) { ([], 0) }
    }

    /// Never needs the real model: a stub stands in for it and is never called (the mic fails first), or no model at all.
    private func failure(audio: Error?, models: Bool) async throws -> (StartFailure?, RecitationBarState) {
        let bar = RecitationBarState()
        bar.beginPreparing()
        let session = RecitationSession(audio: FailingAudio(audio ?? Busy()), barState: bar, recordingFolder: { nil },
                                        loadModels: { models ? { fatalError("the mic failed first, no recogniser is built") } : nil })
        session.start()
        for _ in 0..<200 where bar.startFailure == nil { try await Task.sleep(for: .milliseconds(50)) }
        return (bar.startFailure, bar)
    }

    func testAudioErrorsMapToTheirState() {
        XCTAssertEqual(StartFailure.from(audioError: MicrophoneCaptureError.permissionDenied), .micDenied)
        XCTAssertEqual(StartFailure.from(audioError: MicrophoneCaptureError.restricted), .micRestricted)
        XCTAssertEqual(StartFailure.from(audioError: Busy()), .micFailed)
    }

    func testMicRestrictedRoutesToTheToastWithNoSettingsButton() async throws {
        let (f, bar) = try await failure(audio: MicrophoneCaptureError.restricted, models: true)
        XCTAssertEqual(f, .micRestricted)
        XCTAssertFalse(bar.isRecording); XCTAssertFalse(bar.isPreparing)
        XCTAssertNil(StartFailure.micRestricted.action); XCTAssertNil(StartFailure.micRestricted.actionKey)   // System Settings cannot lift a policy
        XCTAssertNotEqual(StartFailure.micRestricted.announcement(in: .arabic), StartFailure.micRestricted.announcement(in: .english))
    }

    func testTheSameFailureAgainIsANewToast() {
        let bar = RecitationBarState()
        bar.failToStart(.micFailed)
        let first = bar.startFailureSerial
        bar.failToStart(.micFailed)
        XCTAssertEqual(bar.startFailure, .micFailed)
        XCTAssertGreaterThan(bar.startFailureSerial, first, "the toast's identity changes, so its timer starts over")
    }

    func testMissingModelRoutesToTheToast() async throws {
        let (f, bar) = try await failure(audio: nil, models: false)
        XCTAssertEqual(f, .modelMissing)
        XCTAssertFalse(bar.isRecording); XCTAssertFalse(bar.isPreparing)
    }

    func testMicDeniedRoutesToTheToast() async throws {
        let (f, bar) = try await failure(audio: MicrophoneCaptureError.permissionDenied, models: true)
        XCTAssertEqual(f, .micDenied)
        XCTAssertFalse(bar.isRecording); XCTAssertFalse(bar.isPreparing)
    }

    /// The Audio pane's meter pauses while a session is active: a failed start must not leave it so (#49).
    func testAFailedStartIsNoLongerActive() async throws {
        let bar = RecitationBarState()
        bar.beginPreparing()
        let session = RecitationSession(audio: FailingAudio(Busy()), barState: bar, recordingFolder: { nil },
                                        loadModels: { { fatalError("the mic failed first, no recogniser is built") } })
        session.start()
        XCTAssertTrue(RecitationSession.isActive)
        for _ in 0..<200 where RecitationSession.isActive { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertEqual(bar.startFailure, .micFailed)
        XCTAssertFalse(RecitationSession.isActive)
        withExtendedLifetime(session) {}  // held, as ContentView holds it
    }

    func testStartFailureRoutesToTheToast() async throws {
        let (f, bar) = try await failure(audio: Busy(), models: true)
        XCTAssertEqual(f, .micFailed)
        XCTAssertFalse(bar.isRecording); XCTAssertFalse(bar.isPreparing)
    }

    func testNewStartClearsTheToast() {
        let bar = RecitationBarState()
        bar.failToStart(.micFailed)
        bar.beginPreparing()
        XCTAssertNil(bar.startFailure)
    }

    func testActions() {
        XCTAssertEqual(StartFailure.micDenied.action, .openSystemSettings)
        XCTAssertEqual(StartFailure.micFailed.action, .tryAgain)
        XCTAssertNil(StartFailure.modelMissing.action, "the model is bundled: nothing to download")
    }

    func testEveryToastStringIsInBothLanguages() {
        for f in [StartFailure.micDenied, .micRestricted, .modelMissing, .micFailed] {
            XCTAssertNotEqual(f.announcement(in: .arabic), f.announcement(in: .english))
        }
    }

    // Pure checks: none needs the bundled model, so they run on a fresh clone too.

    func testFailToStartLeavesTheBarIdleWithTheReason() {
        let bar = RecitationBarState()
        bar.beginPreparing()
        bar.failToStart(.micDenied)
        XCTAssertFalse(bar.isPreparing); XCTAssertFalse(bar.isRecording)
        XCTAssertEqual(bar.startFailure, .micDenied)
        bar.failToStart(.micFailed)                                 // a later failure replaces the reason
        XCTAssertEqual(bar.startFailure, .micFailed)
    }

    func testEveryFailureHasItsOwnWordsAndSymbol() {
        let all = [StartFailure.micDenied, .micRestricted, .modelMissing, .micFailed]
        XCTAssertEqual(Set(all.map(\.titleKey)).count, 4)
        XCTAssertEqual(Set(all.map(\.detailKey)).count, 4)
        XCTAssertEqual(StartFailure.modelMissing.symbol, "shippingbox")
        XCTAssertNil(StartFailure.modelMissing.actionKey)
        XCTAssertNotNil(StartFailure.micDenied.actionKey); XCTAssertNotNil(StartFailure.micFailed.actionKey)
        for f in all { XCTAssertTrue(f.announcement(in: .english).contains(". ")) }   // "Title. Detail"
    }

    func testEmptyHistoryShowsTheInvitationNotTheList() {
        XCTAssertFalse(HistoryShell.showsList(hasSessions: false, pending: nil))
    }

    func testToastGoesAfterTenSeconds() {
        var t = ToastTimer()
        XCTAssertFalse(t.expired(at: 100))
        XCTAssertFalse(t.expired(at: 109.9))
        XCTAssertTrue(t.expired(at: 110))
    }

    func testPointerFocusAndVoiceOverHoldTheClock() {
        for hold in [\ToastTimer.hovered, \.focused, \.voiceOver] {
            var t = ToastTimer()
            _ = t.expired(at: 0)
            t[keyPath: hold] = true
            XCTAssertFalse(t.expired(at: 60), "held, so no time passes")
            t[keyPath: hold] = false
            XCTAssertFalse(t.expired(at: 69), "9 s after release")
            XCTAssertTrue(t.expired(at: 71), "10 s in all")
        }
    }
}
