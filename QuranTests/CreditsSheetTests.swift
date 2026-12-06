#if os(macOS)
import XCTest
import SwiftUI
@testable import Quran

@MainActor
final class CreditsSheetTests: XCTestCase {
    /// Esc and Return both close the sheet, also when nothing in it has focus. The window is never shown.
    func testEscAndReturnClose() throws {
        var closed = 0
        let host = NSHostingView(rootView: CreditsSheet(close: { closed += 1 }))
        host.frame = NSRect(x: 0, y: 0, width: 440, height: 460)
        let window = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.2))
        for (code, chars) in [(UInt16(53), "\u{1b}"), (36, "\r")] {
            let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                                       context: nil, characters: chars, charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code))
            XCTAssertTrue(window.performKeyEquivalent(with: event), "key \(code)")
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.1))
        }
        XCTAssertEqual(closed, 2)
    }
}
#endif
