import Foundation
import Testing
@testable import Quran

struct LocalisationTests {
    private func stats(_ n: Int, _ l: AppLanguage) -> String {
        let percent = 96
        return String(localized: "\(percent)% \u{00B7} \(n) mistakes", bundle: l.bundle, locale: l.locale)
    }
    private func mistakes(_ n: Int, _ l: AppLanguage) -> String { String(stats(n, l).dropFirst(6)) }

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

    @Test func statsKeepOrderAndLatinDigits() {
        #expect(stats(2, .english) == "96% \u{00B7} 2 mistakes")
        #expect(stats(3, .arabic) == "96% \u{00B7} 3 أخطاء")
    }

    @Test func languageBundlesExist() {
        for l in AppLanguage.allCases { #expect(l.bundle != .main) }
    }

    @Test func storedChoiceWinsOverSystem() {
        #expect(AppLanguage.resolve("ar") == .arabic)
        #expect(AppLanguage.resolve("en") == .english)
        #expect(AppLanguage.arabic.layoutDirection == .rightToLeft)
    }
}
