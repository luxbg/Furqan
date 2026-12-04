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

    func testWarmReplacesEveryWhiteWithItsInk() throws {
        XCTAssertGreaterThan(try count(render(.charcoal), (255, 255, 255)), 500)
        let warm = try render(.warm)
        XCTAssertEqual(try count(warm, (255, 255, 255)), 0)
        XCTAssertGreaterThan(try count(warm, (233, 220, 191)), 500)
        XCTAssertGreaterThan(try count(render(.black), (0, 0, 0)), 100_000)
    }

    func testStateColoursIgnoreTheShade() throws {
        let red = ["md-word-002": 2]
        XCTAssertGreaterThan(try count(render(.warm, states: red), (0xE5, 0x53, 0x4B)), 50)
    }

    func testGoldEasesToTheShadesInk() {
        for shade in PageShade.allCases {
            let ink = shade.inkRGB
            XCTAssertEqual(PageRenderer.goldToInk(1, shade), Color(red: ink.r / 255, green: ink.g / 255, blue: ink.b / 255))
        }
    }
}
