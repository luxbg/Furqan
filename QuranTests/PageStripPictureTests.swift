#if os(macOS)
import AppKit
#else
import UIKit
#endif
import SwiftUI
import XCTest
@testable import Quran

/// Review pictures of the page strip and the index on the real page, both languages, light and dark (#205). Drawn off screen;
/// written only when QURAN_SHOT_DIR is set. Run for a Mac and for an iPhone simulator.
@MainActor
final class PageStripPictureTests: XCTestCase {
    func testPictures() async throws {
        guard let dir = ProcessInfo.processInfo.environment["QURAN_SHOT_DIR"] else { throw XCTSkip("QURAN_SHOT_DIR not set") }
        let right = try XCTUnwrap(PageScenes.scene(page: 501)), left = try XCTUnwrap(PageScenes.scene(page: 502))
        let single = try XCTUnwrap(PageScenes.scene(page: 505))
        #if os(macOS)
        let size = CGSize(width: 1200, height: 760), prefix = "mac"
        #else
        let size = CGSize(width: 393, height: 852), prefix = PhoneLayout.isPhone ? "phone" : "pad"
        #endif
        for language in AppLanguage.allCases {
            for dark in [true, false] {
                let shade: PageShade = dark ? .original : .ivory
                let name = "\(language.rawValue)-\(dark ? "dark" : "light")"
                let phone = PhoneLayout.isPhone
                let page = ZStack(alignment: .bottom) {
                    shade.background
                    HStack(spacing: 24) {
                        if phone {
                            PageCanvas(scene: single, page: 505, opener: false, shade: shade, phone: true, band: 59)
                        } else {
                            PageCanvas(scene: left, page: 502, opener: false, align: .xMax, shade: shade)
                            PageCanvas(scene: right, page: 501, opener: false, align: .xMin, shade: shade)
                        }
                    }
                    .environment(\.layoutDirection, .leftToRight)
                    .padding(.top, phone ? 20 : 6)
                    IdleBar(isPreparing: false, onHistory: {}, onStart: {}, onSettings: {})
                        .padding(.horizontal, 16)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
                    PageStripDock(page: phone ? 505 : 501, position: phone ? 505 : 501, step: phone ? 1 : 2, returnPage: 151, go: { _ in }, goBack: {}, digits: .western)
                        .padding(.bottom, phone ? 30 : 12)
                }
                try await shot("\(prefix)-reading-\(name)", page, dir: dir, size: size, language: language, dark: dark)

                let sheet = phone ? CGSize(width: 393, height: 760) : CGSize(width: 360, height: 480)
                for (tab, label) in [(GoToView.Tab.surah, "surah"), (.juz, "juz"), (.hizb, "hizb"), (.page, "page")] {
                    try await shot("\(prefix)-goto-\(label)-\(name)", GoToView(page: 505, digits: .western, initialTab: tab, close: {}, go: { _ in }),
                                   dir: dir, size: sheet, language: language, dark: dark)
                }
            }
        }
    }

    private func shot(_ name: String, _ view: some View, dir: String, size: CGSize, language: AppLanguage, dark: Bool) async throws {
        let root = view.frame(width: size.width, height: size.height)
            .environment(\.locale, language.locale)
            .environment(\.layoutDirection, language.layoutDirection)
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let url = URL(fileURLWithPath: dir).appendingPathComponent("\(name).png")
        #if os(macOS)
        let host = NSHostingView(rootView: root)
        host.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)  // never ordered in
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = host
        for _ in 0..<8 { host.layoutSubtreeIfNeeded(); try await Task.sleep(for: .milliseconds(150)) }
        let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: url)
        #else
        let host = UIHostingController(rootView: root.ignoresSafeArea())
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: size)
        window.overrideUserInterfaceStyle = dark ? .dark : .light
        window.rootViewController = host
        window.makeKeyAndVisible()
        for _ in 0..<8 { window.layoutIfNeeded(); try await Task.sleep(for: .milliseconds(150)) }
        let image = UIGraphicsImageRenderer(size: size).image { _ in window.drawHierarchy(in: window.bounds, afterScreenUpdates: true) }
        window.isHidden = true
        try XCTUnwrap(image.pngData()).write(to: url)
        #endif
    }
}
