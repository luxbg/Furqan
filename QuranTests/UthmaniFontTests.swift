import XCTest
import AppKit
@testable import Quran

final class UthmaniFontTests: XCTestCase {
    func testUthmaniFontIsBundledAndLoads() {
        let name = MistakePopover.uthmaniFontName
        XCTAssertNotNil(NSFont(name: name, size: 20), "font \(name) not registered")
    }
}
