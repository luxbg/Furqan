#if os(macOS)
import AppKit
#endif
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

    #if os(macOS)
    private func render<V: View>(_ view: V, size: CGSize = CGSize(width: 300, height: 60)) -> NSBitmapImageRep? {
        let r = ImageRenderer(content: view.frame(width: size.width, height: size.height).background(Color.white))
        r.scale = 1
        return r.cgImage.map(NSBitmapImageRep.init(cgImage:))
    }
    #endif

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

    @Test func reciteAgainCueFollowsLanguageAndDigitStyle() {
        let en = HistoryText(language: .english)
        let ar = HistoryText(language: .arabic, digits: .arabicIndic)
        #expect(en.s("From verse \(en.num(12))") == "From verse 12")
        #expect(ar.s("From verse \(ar.num(12))") == "من الآية \u{2068}١٢\u{2069}")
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
    #if os(macOS)
    @Test func statsTextFollowsEnvironmentLocale() throws {
        let live = render(inLanguage(statsText((percent: 96, mistakes: 2)), .arabic))
        let expected = render(inLanguage(Text(verbatim: "96% \u{00B7} خطآن"), .arabic))
        let english = render(inLanguage(statsText((percent: 96, mistakes: 2)), .english))
        #expect(try #require(live).tiffRepresentation == (try #require(expected)).tiffRepresentation)
        #expect(live?.tiffRepresentation != english?.tiffRepresentation)
    }

    private func hostImage<V: View>(_ v: V, size: CGSize) throws -> NSBitmapImageRep {
        // NSHostingView rather than ImageRenderer (which draws ScrollViews empty); never shown on screen.
        let host = NSHostingView(rootView: v.frame(width: size.width, height: size.height))
        host.frame = CGRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()
        let img = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: img)
        return img
    }

    /// Horizontal centre of the green pixels, as a fraction of the width.
    private func greenCentre(_ img: NSBitmapImageRep) -> Double? {
        var sum = 0, n = 0
        for y in 0..<img.pixelsHigh { for x in 0..<img.pixelsWide {
            guard let c = img.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
            if c.greenComponent > c.redComponent + 0.12 && c.greenComponent > c.blueComponent + 0.12 { sum += x; n += 1 }
        } }
        return n > 20 ? Double(sum) / Double(n) / Double(img.pixelsWide) : nil
    }

    /// The real recording bar floats at the trailing edge: the green score ring sits right in English and left in Arabic.
    @Test func realBarMirrorsInArabic() throws {
        func dot(_ l: AppLanguage) throws -> Double {
            let state = RecitationBarState()
            state.isRecording = true
            let bar = RecitationControlBar(state: state, onStartReciting: {}, onStopReciting: {}, onHistory: {}, onSettings: {})
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
            let img = try hostImage(inLanguage(bar, l).background(Color.black), size: CGSize(width: 400, height: 400))
            return try #require(greenCentre(img))
        }
        #expect(try dot(.english) > 0.6)
        #expect(try dot(.arabic) < 0.4)
    }

    /// The mushaf modifier: a spread of two pages keeps its order (first child on the left) under both languages.
    @Test func mushafLayoutIgnoresLanguage() throws {
        func firstChildIsLeft(_ l: AppLanguage) throws -> Bool {
            let row = HStack(spacing: 0) { Color.green.frame(width: 50); Color.blue.frame(width: 50) }
            let img = try hostImage(inLanguage(row.mushafLayout(), l), size: CGSize(width: 100, height: 20))
            return try #require(greenCentre(img)) < 0.5
        }
        #expect(try firstChildIsLeft(.arabic))
        #expect(try firstChildIsLeft(.english))
    }

    /// The real composition ContentView uses: pages stay left-to-right while the bar over them goes to the trailing edge (right in English, left in Arabic).
    @Test func stagePinsPagesAndMirrorsBar() throws {
        func layout(_ l: AppLanguage) throws -> (redOnLeft: Bool, dotOnRight: Bool) {
            let state = RecitationBarState()
            state.isRecording = true
            let pages = HStack(spacing: 0) { Color.red; Color.blue }
            let stage = pages.mushafStage(background: .black, overlay: { EmptyView() }) {
                RecitationControlBar(state: state, onStartReciting: {}, onStopReciting: {}, onHistory: {}, onSettings: {})
            }
            let img = try hostImage(inLanguage(stage, l), size: CGSize(width: 400, height: 400))
            var redX = 0, n = 0
            for y in 0..<100 { for x in 0..<img.pixelsWide {
                if let c = img.colorAt(x: x, y: y)?.usingColorSpace(.sRGB), c.redComponent > 0.8, c.blueComponent < 0.3 { redX += x; n += 1 }
            } }
            let red = Double(redX) / Double(max(n, 1)) / Double(img.pixelsWide)
            return (red < 0.5, try #require(greenCentre(img)) > 0.5)
        }
        let en = try layout(.english), ar = try layout(.arabic)
        #expect(en.redOnLeft && ar.redOnLeft)
        #expect(en.dotOnRight && !ar.dotOnRight)
    }

    /// The overlay layer of the stage (History, Session) follows the app language; the pages under it stay pinned left-to-right.
    @Test func stageOverlayMirrorsWhilePagesStayPut() throws {
        func marker(_ l: AppLanguage) throws -> (orangeOnLeft: Bool, redOnLeft: Bool) {
            let pages = HStack(spacing: 0) { Color.red; Color.blue }
            let stage = pages.mushafStage(background: .black, pagesHidden: true, overlay: {
                HStack { Color.orange.frame(width: 40, height: 40); Spacer() }.frame(maxHeight: .infinity, alignment: .top)
            }, bar: { EmptyView() })
            let img = try hostImage(inLanguage(stage, l), size: CGSize(width: 400, height: 400))
            func centre(_ hit: (NSColor) -> Bool) -> Double {
                var sum = 0, n = 0
                for y in 0..<100 { for x in 0..<img.pixelsWide {
                    if let c = img.colorAt(x: x, y: y)?.usingColorSpace(.sRGB), hit(c) { sum += x; n += 1 }
                } }
                return Double(sum) / Double(max(n, 1)) / Double(img.pixelsWide)
            }
            let orange = centre { $0.redComponent > 0.9 && $0.greenComponent > 0.4 && $0.greenComponent < 0.7 && $0.blueComponent < 0.2 }
            let red = centre { $0.redComponent > 0.9 && $0.greenComponent < 0.2 && $0.blueComponent < 0.2 }
            return (orange < 0.5, red < 0.5)
        }
        let en = try marker(.english), ar = try marker(.arabic)
        #expect(en.orangeOnLeft && !ar.orangeOnLeft)
        #expect(en.redOnLeft && ar.redOnLeft)
    }

    /// The gallery in both languages: the halves differ, and the Arabic half is mirrored. Set LOCALISATION_PNG_DIR to keep the picture.
    @Test func galleryRendersBothDirections() throws {
        let img = try hostImage(KitGallery(), size: CGSize(width: 1100, height: 900))
        let w = img.pixelsWide / 2
        func half(_ x0: Int) -> [UInt8] {
            (0..<img.pixelsHigh).flatMap { y in (0..<w).map { x in UInt8((img.colorAt(x: x0 + x, y: y)?.brightnessComponent ?? 0) * 255) } }
        }
        let (en, ar) = (half(0), half(w))
        #expect(en.contains { $0 > 200 })
        #expect(en != ar)
        if let dir = ProcessInfo.processInfo.environment["LOCALISATION_PNG_DIR"], let png = img.representation(using: .png, properties: [:]) {
            try png.write(to: URL(fileURLWithPath: dir).appendingPathComponent("gallery-en-ar.png"))
        }
    }
    #endif
}
