import XCTest
import SwiftUI
@testable import Quran

/// Word states of a page mid-recitation, for tests.
enum PageStates {
    /// The page as the app draws it, at `size` points (scale 2), over transparent.
    #if os(macOS)
    @MainActor static func picture(page: Int, size: CGSize, align: MushafPage.TextAlign, states: [String: Int]? = nil) throws -> NSBitmapImageRep {
        let scene = try XCTUnwrap(PageScenes.scene(page: page))
        let a: PageGeometry.Align = align == .leading ? .xMin : align == .trailing ? .xMax : .xMid
        let r = ImageRenderer(content: PageCanvas(scene: scene, page: page, opener: page <= 2, align: a, states: states).frame(width: size.width, height: size.height))
        r.scale = 2
        return try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(r.nsImage?.tiffRepresentation)))
    }
    #endif

    static func midRecitation(page: Int = 415) throws -> (off: [String: Int], on: [String: Int], recited: [String: Int], flats: [Int]) {
        let db = Q.database
        let flats = try XCTUnwrap(db.flatIndicesByPage[page])
        var snapshot = TrackerSnapshot()
        snapshot.phase = .tracking
        snapshot.bound = flats[0]
        snapshot.currentWord = flats[22]
        for (i, flat) in flats[..<22].enumerated() { snapshot.statuses[flat] = [3, 11].contains(i) ? .correctAfterMistake : .correct }
        var next = snapshot
        next.statuses[flats[22]] = .correct
        next.statuses[flats[23]] = .correct
        next.currentWord = flats[23]
        return (wordRenderStates(page: page, snapshot: snapshot, database: db),
                wordRenderStates(page: page, snapshot: snapshot, database: db, showAll: true),
                wordRenderStates(page: page, snapshot: next, database: db), flats)
    }
}

final class PageLabelTests: XCTestCase {
    func testPageLabelIsLocalised() {
        let en = String(localized: "Quran page \(415)", bundle: AppLanguage.english.bundle, locale: AppLanguage.english.locale)
        let ar = String(localized: "Quran page \(415)", bundle: AppLanguage.arabic.bundle, locale: AppLanguage.arabic.locale)
        XCTAssertEqual(en, "Quran page 415")
        XCTAssertTrue(ar.contains("415") && ar != en, ar)
    }
}

/// The gap between the two pages of a spread.
final class SpreadSpacingTests: XCTestCase {
    func testSpreadSpacing() {
        XCTAssertEqual(PageFit.spreadSpacing(width: 420), 16)
        XCTAssertEqual(PageFit.spreadSpacing(width: 900), 22.5, accuracy: 0.01)
        XCTAssertEqual(PageFit.spreadSpacing(width: 3000), 40)
        XCTAssertLessThanOrEqual(PageFit.spreadSpacing(width: 1000), PageFit.spreadSpacing(width: 1400))
    }
}

/// Review pictures, written only when QURAN_SHOT_DIR is set (they are not checks).
#if os(macOS)
@MainActor
final class PagePictureTests: XCTestCase {
    private func dir() throws -> String {
        guard let dir = ProcessInfo.processInfo.environment["QURAN_SHOT_DIR"] else { throw XCTSkip("set QURAN_SHOT_DIR to write pictures") }
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        return dir
    }

    private func write(_ rep: NSBitmapImageRep, _ path: String) throws {
        try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: path))
    }

    /// The "before" pictures in docs/review/104 (size-before-*) are main's layout (bottom bar, `BarRenderTests.legacyBottomInset`) with
    /// main's horizontal bar; they were drawn by the picture test of commit b71f7b4, which still had both layouts (run it in a
    /// worktree at that commit with its window sizes changed): this test only draws the new layout.
    ///
    /// A spread at window sizes with the real bar (the one ContentView shows, in the real overlay slot) floating over it, idle and
    /// recording; pages as the app lays them out (text pinned to the inner edges, spread centred in the window, the whole height).
    /// Files: size-after-<name>-<idle|rec>[-arabic].png. Arabic (QURAN_SHOT_AR=1): Arabic strings, bar on the left.
    func testWriteSizingPictures() async throws {
        let dir = try dir()
        let arabic = ProcessInfo.processInfo.environment["QURAN_SHOT_AR"] != nil
        for (name, size) in [("typical", CGSize(width: 1512, height: 912)), ("half", CGSize(width: 756, height: 949)), ("mid", CGSize(width: 900, height: 880)), ("narrow", CGSize(width: 420, height: 760))] {
            for recording in [false, true] {
                try await writeWindow(size: size, recording: recording, hint: false, arabic: arabic, to: "\(dir)/size-after-\(name)-\(recording ? "rec" : "idle")\(arabic ? "-arabic" : "").png")
            }
        }
    }

    /// The pill after the eye was tapped: the hint beside the pill, level with the eye, over the page.
    func testWriteHintPicture() async throws {
        let dir = try dir()
        for (name, size) in [("typical", CGSize(width: 1512, height: 912)), ("narrow", CGSize(width: 420, height: 760))] {
            try await writeWindow(size: size, recording: true, hint: true, arabic: false, to: "\(dir)/size-after-\(name)-hint.png")
        }
    }

    private func writeWindow(size: CGSize, recording: Bool, hint: Bool, arabic: Bool, to path: String) async throws {
        let each = BarRenderTests.cell(window: size, before: false)
        let single = size.width < PageFit.singlePageMaxWidth
        let spacing = single ? 0 : PageFit.spreadSpacing(width: size.width)
        let canvas = NSImage(size: size)
        canvas.lockFocus()
        NSColor(red: 0.141, green: 0.137, blue: 0.133, alpha: 1).setFill()
        NSRect(origin: .zero, size: size).fill()
        // Left page is the even one (trailing-aligned), the right page the odd one (leading-aligned).
        for (i, page) in (single ? [415] : [416, 415]).enumerated() {
            let align: MushafPage.TextAlign = single ? .center : (page % 2 == 1 ? .leading : .trailing)
            let image = NSImage(size: each); image.addRepresentation(try PageStates.picture(page: page, size: each, align: align))
            image.draw(in: NSRect(x: CGFloat(i) * (each.width + spacing), y: PageFit.bottomMargin, width: each.width, height: each.height))
        }
        Self.bar(size: size, recording: recording, arabic: arabic, hint: hint)?.draw(in: NSRect(origin: .zero, size: size))
        canvas.unlockFocus()
        try write(try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(canvas.tiffRepresentation))), path)
    }

    /// The upright pill and the idle column side by side: English, 128 mistakes, Arabic with Eastern and Western digits.
    func testWriteUprightPillSheet() throws {
        let dir = try dir()
        func pill(_ n: Int, _ lang: AppLanguage, _ digits: DigitStyle) -> some View {
            RecordingPill(percent: 92, mistakes: n, showsWholePage: false, onToggleEye: {}, onDone: {}, digitStyle: digits)
                .environment(\.locale, lang.locale).environment(\.layoutDirection, lang.layoutDirection)
        }
        let items: [(String, AnyView)] = [
            ("idle", AnyView(IdleBar(isPreparing: false, onHistory: {}, onStart: {}, onSettings: {}))),
            ("EN 3", AnyView(pill(3, .english, .western))),
            ("EN 128", AnyView(pill(128, .english, .western))),
            ("AR Eastern", AnyView(pill(3, .arabic, .arabicIndic))),
            ("AR 128 Western", AnyView(pill(128, .arabic, .western))),
        ]
        let board = ZStack {
            HStack(alignment: .center, spacing: 40) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    VStack(spacing: 12) { item.1; Text(item.0).font(.system(size: 13)).foregroundStyle(Theme.textSecondary) }.frame(width: 140)
                }
            }
            Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1)  // the shared centre line
        }
        .padding(40).background(Theme.background)
        let r = ImageRenderer(content: board)
        r.scale = 2
        try write(try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(r.nsImage?.tiffRepresentation))), "\(dir)/upright-pill.png")
    }

    /// The real bar in the real slot, transparent around it, the size of the window.
    private static func bar(size: CGSize, recording: Bool, arabic: Bool, hint: Bool) -> NSImage? {
        let state = RecitationBarState()
        if recording {
            state.reviewStats = (92, 3)
            state.startRecording(settings: AppSettings(defaults: UserDefaults(suiteName: "PagePictureTests.\(UUID().uuidString)")!))
            if hint { state.toggleEye(hintFor: .seconds(600)) }
        }
        let language: AppLanguage = arabic ? .arabic : .english
        let view = Color.clear
            .mushafStage(background: .clear, overlay: { EmptyView() },
                         bar: { RecitationControlBar(state: state, onStartReciting: {}, onStopReciting: {}, onHistory: {}, onSettings: {}) })
            .frame(width: size.width, height: size.height)
            .environment(\.locale, language.locale).environment(\.layoutDirection, language.layoutDirection)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        return renderer.nsImage
    }
}
#endif
