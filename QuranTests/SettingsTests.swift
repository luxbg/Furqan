import XCTest
@testable import Quran

final class SettingsTests: XCTestCase {
    func testSidebarOrderAndBuiltPanes() {
        XCTAssertEqual(SettingsPane.ordered, [.general, .reading, .recitation, .audio, .appearance, .history, .about])
        XCTAssertEqual(SettingsPane.allCases.filter(\.isBuilt), [.general, .reading, .recitation, .appearance, .history, .about])
    }

    func testArrowMovementStopsAtEnds() {
        XCTAssertEqual(SettingsPane.general.moved(by: -1), .general)
        XCTAssertEqual(SettingsPane.general.moved(by: 1), .reading)
        XCTAssertEqual(SettingsPane.history.moved(by: 1), .about)
        XCTAssertEqual(SettingsPane.about.moved(by: 1), .about)
    }

    func testPageNumberStaysArabicIndicWhateverTheDigitStyle() {
        for style in DigitStyle.allCases { XCTAssertEqual(DigitPreview(language: .arabic, digits: style).page, "٥٢") }
    }

    func testDigitStyleChangesScoreAndDateInArabic() {
        let western = DigitPreview(language: .arabic, digits: .western)
        let indic = DigitPreview(language: .arabic, digits: .arabicIndic)
        XCTAssertTrue(western.score.contains("92"))
        XCTAssertTrue(indic.score.contains("٩٢"))
        XCTAssertTrue(indic.dateText.contains("٢٠٢٦"))
        XCTAssertNotEqual(western.dateText, indic.dateText)
    }

    func testEnglishIgnoresDigitStyle() {
        let a = DigitPreview(language: .english, digits: .western), b = DigitPreview(language: .english, digits: .arabicIndic)
        XCTAssertEqual(a.score, b.score)
        XCTAssertEqual(a.dateText, b.dateText)
    }

    func testLanguageSettingTakesEffectThroughSharedKey() {
        let suite = UserDefaults(suiteName: "SettingsTests")!
        defer { suite.removePersistentDomain(forName: "SettingsTests") }
        let s = AppSettings(defaults: suite)
        s.language = .arabic
        XCTAssertEqual(AppLanguage.resolve(suite.string(forKey: AppLanguage.key)), .arabic)
        s.language = nil
        XCTAssertEqual(suite.string(forKey: AppLanguage.key), AppLanguage.systemRawValue)
    }
}
