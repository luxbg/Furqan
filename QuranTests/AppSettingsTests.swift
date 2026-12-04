import XCTest
@testable import Quran

final class AppSettingsTests: XCTestCase {
    private var suite: UserDefaults!
    private let suiteName = "AppSettingsTests"

    override func setUp() {
        super.setUp()
        suite = UserDefaults(suiteName: suiteName)
        suite.removePersistentDomain(forName: suiteName)
    }
    override func tearDown() { suite.removePersistentDomain(forName: suiteName); super.tearDown() }

    func testDefaults() {
        let s = AppSettings(defaults: suite)
        XCTAssertNil(s.language)
        XCTAssertEqual(s.digitStyle, .western)
        XCTAssertEqual(s.pageLayout, .auto)
        XCTAssertTrue(s.followCursor)
        XCTAssertEqual(s.brightness, 1)
        XCTAssertEqual(s.strictness, .strict)
        XCTAssertEqual(s.mistakeFeedback, .redKeepGoing)
        XCTAssertTrue(s.hintAfterPause)
        XCTAssertEqual(s.hintDelaySeconds, 3)
        XCTAssertTrue(s.startPageHidden)
        XCTAssertNil(s.inputDeviceUID)
        XCTAssertEqual(s.appearance, .dark)
        XCTAssertEqual(s.lightPage, .ivory)
        XCTAssertEqual(s.darkPage, .original)
        XCTAssertTrue(s.keepRecordings)
        XCTAssertEqual(s.deleteRecordingsAfterDays, 30)
        XCTAssertNil(s.keepHistoryDays)
    }

    func testLanguageSharesAppLanguageKey() {
        let s = AppSettings(defaults: suite)
        s.language = .arabic
        XCTAssertEqual(suite.string(forKey: AppLanguage.key), "ar")
        XCTAssertEqual(AppLanguage.resolve(suite.string(forKey: AppLanguage.key)), .arabic)
        s.language = nil
        XCTAssertEqual(suite.string(forKey: AppLanguage.key), AppLanguage.systemRawValue)
        XCTAssertNil(AppSettings(defaults: suite).language)
    }

    func testLegacyLanguageValuesFallBackToSystem() {
        suite.set("arabic", forKey: AppLanguage.key)
        XCTAssertNil(AppSettings(defaults: suite).language)
        suite.set("ar", forKey: AppLanguage.key)
        XCTAssertEqual(AppSettings(defaults: suite).language, .arabic)
    }

    func testPersistence() {
        let s = AppSettings(defaults: suite)
        s.language = .arabic
        s.digitStyle = .arabicIndic
        s.strictness = .standard
        s.startPageHidden = false
        s.hintDelaySeconds = 5
        s.inputDeviceUID = "mic-1"
        s.deleteRecordingsAfterDays = nil
        s.keepHistoryDays = 90
        let r = AppSettings(defaults: suite)
        XCTAssertEqual(r.language, .arabic)
        XCTAssertEqual(r.digitStyle, .arabicIndic)
        XCTAssertEqual(r.strictness, .standard)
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
        XCTAssertEqual(s.strictness, .strict)
        XCTAssertEqual(s.brightness, 1)
    }

    func testClampOnSet() {
        let s = AppSettings(defaults: suite)
        s.brightness = 5
        s.hintDelaySeconds = 0
        s.keepHistoryDays = 1_000_000
        s.deleteRecordingsAfterDays = -3
        XCTAssertEqual(s.brightness, 1)
        XCTAssertEqual(s.hintDelaySeconds, 1)
        XCTAssertEqual(s.keepHistoryDays, 3650)
        XCTAssertNil(s.deleteRecordingsAfterDays)
        let r = AppSettings(defaults: suite)
        XCTAssertEqual(r.brightness, 1)
        XCTAssertEqual(r.hintDelaySeconds, 1)
        XCTAssertEqual(r.keepHistoryDays, 3650)
        XCTAssertNil(r.deleteRecordingsAfterDays)
    }

    func testRemainingRoundTrip() {
        let s = AppSettings(defaults: suite)
        s.pageLayout = .facing
        s.followCursor = false
        s.brightness = 0.4
        s.mistakeFeedback = .none
        s.hintAfterPause = false
        s.appearance = .system
        s.lightPage = .white
        s.darkPage = .black
        s.keepRecordings = false
        let r = AppSettings(defaults: suite)
        XCTAssertEqual(r.pageLayout, .facing)
        XCTAssertFalse(r.followCursor)
        XCTAssertEqual(r.brightness, 0.4)
        XCTAssertEqual(r.mistakeFeedback, MistakeFeedback.none)
        XCTAssertFalse(r.hintAfterPause)
        XCTAssertEqual(r.appearance, .system)
        XCTAssertEqual(r.pageShade(dark: false), .white)
        XCTAssertEqual(r.pageShade(dark: true), .black)
        XCTAssertFalse(r.keepRecordings)
    }

    func testRemovedDarkPagesReadAsOriginal() {
        for old in ["warm", "charcoal"] {
            suite.set(old, forKey: "darkPage")
            XCTAssertEqual(AppSettings(defaults: suite).darkPage, .original, old)
        }
    }

    func testAPageOfTheWrongModeReadsAsTheDefault() {
        suite.set("black", forKey: "lightPage")
        suite.set("ivory", forKey: "darkPage")
        let s = AppSettings(defaults: suite)
        XCTAssertEqual(s.lightPage, .ivory)
        XCTAssertEqual(s.darkPage, .original)
    }

    func testLowerAndUpperBoundsOnSet() {
        let s = AppSettings(defaults: suite)
        s.brightness = -2
        s.hintDelaySeconds = 99
        XCTAssertEqual(s.brightness, 0)
        XCTAssertEqual(s.hintDelaySeconds, 10)
        let r = AppSettings(defaults: suite)
        XCTAssertEqual(r.brightness, 0)
        XCTAssertEqual(r.hintDelaySeconds, 10)
    }

    func testStoredRetentionClampedOnLoad() {
        suite.set(1_000_000, forKey: "keepHistoryDays")
        suite.set(-5, forKey: "deleteRecordingsAfterDays")
        let s = AppSettings(defaults: suite)
        XCTAssertEqual(s.keepHistoryDays, 3650)
        XCTAssertNil(s.deleteRecordingsAfterDays)
    }
}
