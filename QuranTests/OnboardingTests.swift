import XCTest
import AVFoundation
@testable import Quran

final class OnboardingTests: XCTestCase {
    private var suite: UserDefaults!
    private let suiteName = "OnboardingTests"

    override func setUp() {
        super.setUp()
        suite = UserDefaults(suiteName: suiteName)
        suite.removePersistentDomain(forName: suiteName)
    }
    override func tearDown() { suite.removePersistentDomain(forName: suiteName); super.tearDown() }

    func testFirstRunFlagDefaultsOffAndPersists() {
        let s = AppSettings(defaults: suite)
        XCTAssertFalse(s.onboardingDone)
        s.onboardingDone = true
        XCTAssertTrue(AppSettings(defaults: suite).onboardingDone)
    }

    func testShowsOnFirstLaunchOnly() {
        var state = OnboardingState()
        state.launch(done: false)
        XCTAssertTrue(state.isOpen)
        state.close()
        state.launch(done: true)
        XCTAssertFalse(state.isOpen)
    }

    func testForcedLaunchShowsEvenWhenDone() {
        var state = OnboardingState()
        state.launch(done: true, forced: true)
        XCTAssertTrue(state.isOpen)
    }

    func testReopenFromSettingsAfterDone() {
        var state = OnboardingState()
        state.launch(done: true)
        state.reopen()
        XCTAssertTrue(state.isOpen)
        state.close()
        XCTAssertFalse(state.isOpen)
    }

    func testMicStatusMapping() {
        XCTAssertEqual(MicAccess(.notDetermined), .notDetermined)
        XCTAssertEqual(MicAccess(.authorized), .authorized)
        XCTAssertEqual(MicAccess(.denied), .denied)
        XCTAssertEqual(MicAccess(.restricted), .denied)
    }

    func testEyeHintOnlyWhileRecordingWithPageHidden() {
        let h = FirstUseHints()
        XCTAssertNil(h.current(isRecording: false, showsWholePage: false, mistakes: 0))
        XCTAssertEqual(h.current(isRecording: true, showsWholePage: false, mistakes: 0), .eye)
        XCTAssertNil(h.current(isRecording: true, showsWholePage: true, mistakes: 0))
    }

    func testRedWordHintOutranksEyeAndEachShowsOnce() {
        var h = FirstUseHints()
        XCTAssertEqual(h.current(isRecording: true, showsWholePage: false, mistakes: 1), .redWord)
        h.markSeen(.redWord)
        XCTAssertEqual(h.current(isRecording: true, showsWholePage: false, mistakes: 1), .eye)
        h.markSeen(.eye)
        XCTAssertNil(h.current(isRecording: true, showsWholePage: false, mistakes: 3))
    }

    func testHintFlagsPersist() {
        let s = AppSettings(defaults: suite)
        s.seenEyeHint = true
        s.seenRedWordHint = true
        let again = AppSettings(defaults: suite)
        XCTAssertTrue(again.seenEyeHint)
        XCTAssertTrue(again.seenRedWordHint)
    }
}
