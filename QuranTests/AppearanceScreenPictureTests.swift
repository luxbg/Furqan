#if os(macOS)
import XCTest
import SwiftUI
@testable import Quran

/// Review pictures of the main window and the History screens in light and dark (#50); written only when QURAN_SHOT_DIR and
/// QURAN_HISTORY_FIXTURE are set (the fixture store, never the real one).
@MainActor
final class AppearanceScreenPictureTests: XCTestCase {
    private struct Overlaid: View {
        let overlay: Overlay
        @FocusState private var focus: Bool
        var body: some View { OverlayHost(overlay: overlay, router: .constant(OverlayRouter()), sideInset: 0, keyboardFocus: $focus) }
    }

    func testScreenPictures() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let dir = env["QURAN_SHOT_DIR"], env["QURAN_HISTORY_FIXTURE"] != nil else { throw XCTSkip("QURAN_SHOT_DIR / QURAN_HISTORY_FIXTURE not set") }
        let first = try XCTUnwrap(PageScenes.scene(page: 1)), second = try XCTUnwrap(PageScenes.scene(page: 2))
        let states = ["md-word-003": 2, "md-word-007": 4, "md-word-012": 7, "md-word-015": 5, "md-word-017": 6, "md-word-018": 6, "md-word-019": 3]
        for dark in [false, true] {
            let shade: PageShade = dark ? .original : .ivory
            let window = HStack(spacing: 0) {
                PageCanvas(scene: second, page: 2, opener: true, shade: shade)
                PageCanvas(scene: first, page: 1, opener: true, states: states, shade: shade)
                VStack(spacing: 24) {
                    RecordingPill(percent: 96, mistakes: 2, showsWholePage: false, onToggleEye: {}, onDone: {})
                    IdleBar(isPreparing: false, onHistory: {}, onStart: {}, onSettings: {})
                }
                .padding(.horizontal, 20)
            }
            .environment(\.layoutDirection, .leftToRight)
            .background(shade.background)
            try await shot("window", window, dir: dir, dark: dark, size: CGSize(width: 1100, height: 700))
            try await shot("history", Overlaid(overlay: .history), dir: dir, dark: dark, size: CGSize(width: 900, height: 900))
            try await shot("session", Overlaid(overlay: .session(1)), dir: dir, dark: dark, size: CGSize(width: 900, height: 900))
            let settings = AppSettings(defaults: try XCTUnwrap(UserDefaults(suiteName: "shots-\(UUID().uuidString)")))
            try await shot("welcome", OnboardingSheet(settings: settings, begin: {}, skip: {}, initialMic: .authorized, refreshesOnActivate: false), dir: dir, dark: dark, size: CGSize(width: 560, height: 640))
            try await shot("credits", CreditsSheet(close: {}), dir: dir, dark: dark, size: CGSize(width: 440, height: 460))
        }
    }

    private func shot(_ name: String, _ view: some View, dir: String, dark: Bool, size: CGSize) async throws {
        let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height).background(Theme.background))
        host.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = host
        for _ in 0..<10 { host.layoutSubtreeIfNeeded(); try await Task.sleep(for: .milliseconds(150)) }
        let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name)-\(dark ? "dark" : "light").png"))
    }
}
#endif
