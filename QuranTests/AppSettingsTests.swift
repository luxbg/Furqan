import XCTest
@testable import Quran

final class AppSettingsTests: XCTestCase {
    private var suite: UserDefaults!
    private let suiteName = "AppSettingsTests"

    override func setUp() {
        suite = UserDefaults(suiteName: suiteName)
        suite.removePersistentDomain(forName: suiteName)
    }
    override func tearDown() { suite.removePersistentDomain(forName: suiteName) }

    func testDefaults() {
        let s = AppSettings(defaults: suite)
        XCTAssertEqual(s.language, .system)
        XCTAssertEqual(s.digitStyle, .western)
        XCTAssertEqual(s.pageLayout, .auto)
        XCTAssertTrue(s.followCursor)
        XCTAssertEqual(s.brightness, 1)
        XCTAssertEqual(s.strictness, .standard)
        XCTAssertEqual(s.mistakeFeedback, .redKeepGoing)
        XCTAssertTrue(s.hintAfterPause)
        XCTAssertEqual(s.hintDelaySeconds, 3)
        XCTAssertTrue(s.startPageHidden)
        XCTAssertNil(s.inputDeviceUID)
        XCTAssertEqual(s.theme, .system)
        XCTAssertTrue(s.keepRecordings)
        XCTAssertEqual(s.deleteRecordingsAfterDays, 30)
        XCTAssertNil(s.keepHistoryDays)
    }

    func testPersistence() {
        let s = AppSettings(defaults: suite)
        s.language = .arabic
        s.digitStyle = .arabicIndic
        s.strictness = .strict
        s.startPageHidden = false
        s.hintDelaySeconds = 5
        s.inputDeviceUID = "mic-1"
        s.deleteRecordingsAfterDays = nil
        s.keepHistoryDays = 90
        let r = AppSettings(defaults: suite)
        XCTAssertEqual(r.language, .arabic)
        XCTAssertEqual(r.digitStyle, .arabicIndic)
        XCTAssertEqual(r.strictness, .strict)
        XCTAssertFalse(r.startPageHidden)
        XCTAssertEqual(r.hintDelaySeconds, 5)
        XCTAssertEqual(r.inputDeviceUID, "mic-1")
        XCTAssertNil(r.deleteRecordingsAfterDays)
        XCTAssertEqual(r.keepHistoryDays, 90)
    }

    func testBadStoredValuesFallBack() {
        suite.set("bogus", forKey: "strictness")
        suite.set(99.0, forKey: "brightness")
        let s = AppSettings(defaults: suite)
        XCTAssertEqual(s.strictness, .standard)
        XCTAssertEqual(s.brightness, 1)
    }
}
