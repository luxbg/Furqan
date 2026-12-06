import XCTest
import SwiftUI
@testable import Quran

/// Light, Dark and the system's choice each give the page the right colours (the iPhone ignored the choice and followed the system).
final class AppearanceModeTests: XCTestCase {
    func testModeMapsToColourScheme() {
        XCTAssertEqual(AppearanceMode.light.colorScheme, .light)
        XCTAssertEqual(AppearanceMode.dark.colorScheme, .dark)
        XCTAssertNil(AppearanceMode.system.colorScheme)
    }

    func testPageShadeFollowsTheChosenScheme() {
        let s = AppSettings(defaults: UserDefaults(suiteName: "AppearanceModeTests")!)
        s.lightPage = .white; s.darkPage = .original
        XCTAssertEqual(s.pageShade(dark: AppearanceMode.light.colorScheme == .dark), .white)
        XCTAssertEqual(s.pageShade(dark: AppearanceMode.dark.colorScheme == .dark), .original)
        XCTAssertTrue(s.pageShade(dark: AppearanceMode.light.colorScheme == .dark).isLight)
    }
}
