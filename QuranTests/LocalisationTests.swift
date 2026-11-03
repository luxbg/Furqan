import Testing
@testable import Quran

struct LocalisationTests {
    private func mistakes(_ n: Int, _ l: AppLanguage) -> String { String(localized: "\(n) mistakes", bundle: l.bundle, locale: l.locale) }

    @Test func englishPlurals() {
        #expect(mistakes(1, .english) == "1 mistake")
        #expect(mistakes(2, .english) == "2 mistakes")
    }

    @Test func arabicPluralForms() {
        #expect(mistakes(0, .arabic) == "لا أخطاء")
        #expect(mistakes(1, .arabic) == "خطأ واحد")
        #expect(mistakes(2, .arabic) == "خطآن")
        #expect(mistakes(3, .arabic) == "3 أخطاء")
        #expect(mistakes(11, .arabic) == "11 خطأً")
        #expect(mistakes(100, .arabic) == "100 خطأ")
    }

    @Test func storedChoiceWinsOverSystem() {
        #expect(AppLanguage.resolve("ar") == .arabic)
        #expect(AppLanguage.resolve("en") == .english)
        #expect(AppLanguage.arabic.layoutDirection == .rightToLeft)
    }
}
