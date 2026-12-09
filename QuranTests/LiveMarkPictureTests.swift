#if os(macOS)
import AppKit
#else
import UIKit
#endif
import SwiftUI
import XCTest
@testable import Quran

/// Review pictures of the live mark-correct popover on the real page (#211): the red word with "I said it right", then the word green
/// with "Marked correct / Undo". Both languages, light and dark. Written only when QURAN_SHOT_DIR is set; run for a Mac and an iPhone simulator.
@MainActor
final class LiveMarkPictureTests: XCTestCase {
    func testPictures() async throws {
        guard let dir = ProcessInfo.processInfo.environment["QURAN_SHOT_DIR"] else { throw XCTSkip("QURAN_SHOT_DIR not set") }
        let db = QuranDatabase()
        let flat = Q.flat(1, 2, 1)
        let scene = try XCTUnwrap(PageScenes.scene(page: 1))
        var s = TrackerSnapshot()
        s.phase = .tracking
        s.bound = 0
        for f in 0..<(flat + 4) where f != flat { s.statuses[f] = .correct; s.committed.revealed.insert(f) }
        s.statuses[flat] = .mistakeCommitted
        s.committed.mistakeWords = [flat]
        s.committed.attempts = [Attempt(flat: flat, heard: "كتاب", start: 0, end: 1)]
        let info = try XCTUnwrap(MistakeInfo(flat: flat, snapshot: s, database: db))
        // The card is the same view on both; the phone shows it in a sheet over the page at phone size and layout (drawn on the Mac when the
        // simulator library is stale).
        for (prefix, size) in [("mac", CGSize(width: 560, height: 700)), ("phone", CGSize(width: 393, height: 852))] {
        for language in AppLanguage.allCases {
            for dark in [true, false] {
                let shade: PageShade = dark ? .original : .ivory
                for marked in [false, true] {
                    let states = wordRenderStates(page: 1, snapshot: s, database: db, markedCorrect: marked ? [flat] : [])
                    let card = MistakeCard(info: info, actions: MistakeActions(marked: marked, set: { _ in }, hear: nil))  // not `appLanguage()`: it would read (and the picture must not write) the stored choice
                        .background(RoundedRectangle(cornerRadius: 12).fill(Theme.raised))
                        .shadow(radius: 12, y: 4)
                    let view = ZStack(alignment: .top) {
                        shade.background
                        PageCanvas(scene: scene, page: 1, opener: true, states: states, shade: shade, phone: prefix == "phone")
                        card.padding(.top, prefix == "phone" ? 400 : 340)
                    }
                    try await shot("\(prefix)-\(marked ? "marked" : "red")-\(language.rawValue)-\(dark ? "dark" : "light")", view,
                                   dir: dir, size: size, language: language, dark: dark)
                }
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
