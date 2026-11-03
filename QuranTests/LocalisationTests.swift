import AppKit
import Foundation
import SwiftUI
import Testing
@testable import Quran

@MainActor
struct LocalisationTests {
    private func stats(_ n: Int, _ l: AppLanguage) -> String {
        let percent = 96
        return String(localized: "\(percent)% \u{00B7} \(n) mistakes", bundle: l.bundle, locale: l.locale)
    }

    private func render<V: View>(_ view: V, size: CGSize = CGSize(width: 300, height: 60)) -> NSBitmapImageRep? {
        let r = ImageRenderer(content: view.frame(width: size.width, height: size.height).background(Color.white))
        r.scale = 1
        return r.cgImage.map(NSBitmapImageRep.init(cgImage:))
    }

    private func inLanguage<V: View>(_ v: V, _ l: AppLanguage) -> some View {
        v.environment(\.locale, l.locale).environment(\.layoutDirection, l.layoutDirection)
    }

    @Test func englishPlurals() {
        #expect(stats(1, .english) == "96% \u{00B7} 1 mistake")
        #expect(stats(2, .english) == "96% \u{00B7} 2 mistakes")
    }

    @Test func arabicPluralForms() {
        let expected = [0: "لا أخطاء", 1: "خطأ واحد", 2: "خطآن", 3: "3 أخطاء", 11: "11 خطأً", 100: "100 خطأ"]
        for (n, text) in expected { #expect(stats(n, .arabic) == "96% \u{00B7} \(text)") }
    }

    @Test func statsKeepOrderAndLatinDigits() {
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

    /// The Text locale path: the bar's stats under the Arabic environment draw the catalog's Arabic, not English.
    @Test func statsTextFollowsEnvironmentLocale() throws {
        let live = render(inLanguage(statsText((percent: 96, mistakes: 2)), .arabic))
        let expected = render(inLanguage(Text(verbatim: "96% \u{00B7} خطآن"), .arabic))
        let english = render(inLanguage(statsText((percent: 96, mistakes: 2)), .english))
        #expect(try #require(live).tiffRepresentation == (try #require(expected)).tiffRepresentation)
        #expect(live?.tiffRepresentation != english?.tiffRepresentation)
    }

    /// Layout direction: the first child sits on the right under the Arabic environment, on the left under English.
    @Test func rowMirrorsInArabicOnly() throws {
        func firstChildIsRight(_ l: AppLanguage) throws -> Bool {
            let row = HStack(spacing: 0) { Color.red.frame(width: 50); Color.blue.frame(width: 50) }
            let img = try #require(render(inLanguage(row, l), size: CGSize(width: 100, height: 20)))
            let c = try #require(img.colorAt(x: 90, y: 10))
            return c.redComponent > 0.9 && c.blueComponent < 0.5
        }
        #expect(try firstChildIsRight(.arabic))
        #expect(try !firstChildIsRight(.english))
    }

    /// Headless visual check: writes the gallery in both languages to a PNG for the PR.
    @Test func galleryRendersBothDirections() throws {
        // NSHostingView rather than ImageRenderer: the gallery's ScrollViews draw empty under ImageRenderer. Never shown on screen.
        let host = NSHostingView(rootView: KitGallery().frame(width: 1100, height: 900))
        host.frame = CGRect(x: 0, y: 0, width: 1100, height: 900)
        host.layoutSubtreeIfNeeded()
        let img = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: img)
        let png = try #require(img.representation(using: .png, properties: [:]))
        let dir = ProcessInfo.processInfo.environment["LOCALISATION_PNG_DIR"] ?? NSTemporaryDirectory()
        try png.write(to: URL(fileURLWithPath: dir).appendingPathComponent("gallery-en-ar.png"))
    }
}
