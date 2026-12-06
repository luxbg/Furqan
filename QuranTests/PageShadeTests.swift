import XCTest
import SwiftUI
@testable import Quran

/// Appearance > Page colour (#50).
@MainActor
final class PageShadeTests: XCTestCase {
    /// How many pixels of the rendered page 1 are within 2 steps of `rgb`.
    private func count(_ image: CGImage, _ rgb: (Int, Int, Int)) throws -> Int {
        let w = image.width, h = image.height
        var px = [UInt8](repeating: 0, count: w * h * 4)
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let ctx = try XCTUnwrap(CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return stride(from: 0, to: px.count, by: 4).filter { abs(Int(px[$0]) - rgb.0) <= 2 && abs(Int(px[$0 + 1]) - rgb.1) <= 2 && abs(Int(px[$0 + 2]) - rgb.2) <= 2 }.count
    }

    private func render(_ shade: PageShade, states: [String: Int]? = nil) throws -> CGImage {
        let scene = try XCTUnwrap(PageScenes.scene(page: 1))
        let r = ImageRenderer(content: PageCanvas(scene: scene, page: 1, opener: true, states: states, shade: shade).frame(width: 520, height: 760).background(shade.background))
        r.scale = 2
        return try XCTUnwrap(r.cgImage)
    }

    func testEveryShadeDrawsItsOwnPaperAndInk() throws {
        XCTAssertGreaterThan(try count(render(.black), (255, 255, 255)), 500)
        let original = try render(.original)
        XCTAssertGreaterThan(try count(original, (0x24, 0x23, 0x22)), 100_000)
        XCTAssertGreaterThan(try count(original, (255, 255, 255)), 500)
        XCTAssertGreaterThan(try count(original, (0x17, 0x16, 0x15)) + count(original, (0x1F, 0x1E, 0x1D)), 100, "the banner keeps its own fills")
        let ivory = try render(.ivory)
        XCTAssertGreaterThan(try count(ivory, (248, 243, 230)), 100_000)
        XCTAssertGreaterThan(try count(ivory, (38, 34, 26)), 500)
        XCTAssertEqual(try count(ivory, (23, 22, 21)), 0, "the banner's dark fill is recoloured on a light page")
    }

    func testWordStatesAreDarkerOnALightPage() throws {
        let red = ["md-word-002": 2]
        XCTAssertGreaterThan(try count(render(.original, states: red), (0xE5, 0x53, 0x4B)), 50)
        XCTAssertGreaterThan(try count(render(.white, states: red), (0xA5, 0x1D, 0x17)), 50)
        XCTAssertEqual(try count(render(.white, states: red), (0xE5, 0x53, 0x4B)), 0)
    }

    /// WCAG contrast of every word state against both light papers: 3:1 at least (glyphs are large text), the mistake 4.5:1.
    #if os(macOS)
    func testLightStateColoursAreReadable() throws {
        func luminance(_ c: Color) throws -> Double {
            let n = try XCTUnwrap(NSColor(c).usingColorSpace(.sRGB))
            let l = [n.redComponent, n.greenComponent, n.blueComponent].map { v in Double(v) <= 0.04045 ? Double(v) / 12.92 : pow((Double(v) + 0.055) / 1.055, 2.4) }
            return 0.2126 * l[0] + 0.7152 * l[1] + 0.0722 * l[2]
        }
        for shade in PageShade.allCases where shade.isLight {
            let paper = try luminance(shade.background)
            for state in [2, 4, 5, 6, 7, 8] {
                let ratio = (paper + 0.05) / (try luminance(XCTUnwrap(PageRenderer.stateColor(state, shade))) + 0.05)
                XCTAssertGreaterThan(ratio, state == 2 || state == 8 ? 4.5 : 3, "\(shade) \(state)")
            }
        }
    }
    #endif

    func testShownMistakesAreUnderlinedOnLightPagesOnly() {
        for shade in PageShade.allCases {
            XCTAssertTrue(PageRenderer.isUnderlined(3, shade))
            XCTAssertEqual(PageRenderer.isUnderlined(2, shade), shade.isLight)
            XCTAssertEqual(PageRenderer.isUnderlined(8, shade), shade.isLight)
            XCTAssertFalse(PageRenderer.isUnderlined(7, shade))
        }
    }

    func testGoldEasesToTheShadesInk() {
        for shade in PageShade.allCases {
            let ink = shade.inkRGB
            XCTAssertEqual(PageRenderer.goldToInk(1, shade), Color(red: ink.r / 255, green: ink.g / 255, blue: ink.b / 255))
        }
    }

    #if os(macOS)
    func testEveryThemeColourFollowsTheAppearance() throws {
        func hex(_ c: Color, _ name: NSAppearance.Name) throws -> String {
            var out = ""
            try XCTUnwrap(NSAppearance(named: name)).performAsCurrentDrawingAppearance {
                let n = NSColor(c).usingColorSpace(.sRGB)!
                out = [n.redComponent, n.greenComponent, n.blueComponent].map { String(format: "%02x", Int(($0 * 255).rounded())) }.joined()
            }
            return out
        }
        XCTAssertEqual(try hex(Theme.background, .aqua), "f4f2ec")
        XCTAssertEqual(try hex(Theme.background, .darkAqua), "242322")
        XCTAssertEqual(try hex(Theme.gold, .aqua), try hex(Theme.gold, .darkAqua))
    }
    #endif
}
