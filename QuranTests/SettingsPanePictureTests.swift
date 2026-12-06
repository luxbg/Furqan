#if os(macOS)
import XCTest
import SwiftUI
@testable import Quran

/// Review pictures of the History and data, Reading, Audio, Appearance and About panes and of a page in each shade, light and dark,
/// English and Arabic; written only when QURAN_SHOT_DIR is set.
@MainActor
final class SettingsPanePictureTests: XCTestCase {
    private func shot(_ name: String, _ view: some View, _ language: AppLanguage, size: CGSize, dark: Bool) throws {
        guard let dir = ProcessInfo.processInfo.environment["QURAN_SHOT_DIR"] else { throw XCTSkip("QURAN_SHOT_DIR not set") }
        let root = view.environment(\.locale, language.locale).environment(\.layoutDirection, language.layoutDirection)
            .frame(width: size.width, height: size.height, alignment: .topLeading).background(Theme.background)
        let host = NSHostingView(rootView: root)
        host.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name)-\(language.rawValue)-\(dark ? "dark" : "light").png"))
    }

    private func model() throws -> HistoryDataModel {
        let store = try SessionStore(path: ":memory:")
        for i in 0..<12 {
            try store.save(SessionRecord(date: Date(timeIntervalSinceNow: Double(-i) * 86_400), firstFlat: 1, lastFlat: 5, firstPage: 1, lastPage: 1, accuracy: 0.9, durationSeconds: 30,
                                         audioPath: "r\(i).m4a", words: (1...5).map { WordResult(flat: $0, outcome: .correct) }, mistakes: []))
        }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("shots-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for i in 0..<12 { try Data(count: 26_000_000).write(to: dir.appendingPathComponent("r\(i).m4a")) }
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let m = HistoryDataModel(store: { store }, folder: { dir }, databaseURL: { nil })
        m.refresh()
        return m
    }

    func testPanePictures() async throws {
        guard ProcessInfo.processInfo.environment["QURAN_SHOT_DIR"] != nil else { throw XCTSkip("QURAN_SHOT_DIR not set") }  // before anything is built
        _ = PageScenes.scene(page: 1)  // the previews draw from the cache in a one-pass picture
        let looks = AppSettings(defaults: try XCTUnwrap(UserDefaults(suiteName: "shots-\(UUID().uuidString)")))
        for (language, dark) in AppLanguage.allCases.flatMap({ l in [(l, false), (l, true)] }) {
            looks.appearance = dark ? .dark : .light
            func shot(_ name: String, _ view: some View, _ language: AppLanguage, size: CGSize) throws { try self.shot(name, view, language, size: size, dark: dark) }
            let size = CGSize(width: 570, height: 760)
            try shot("history-data", HistoryDataPane(model: try model()).padding(.horizontal, 40).padding(.vertical, 24), language, size: CGSize(width: 570, height: 880))
            try shot("reading", ReadingPane().padding(.horizontal, 40).padding(.vertical, 24), language, size: size)
            let mics = InputDevices(all: [InputDevice(id: 1, uid: "usb", name: "USB Audio Device"), InputDevice(id: 2, uid: "in", name: "MacBook Pro Microphone")],
                                    systemDefault: InputDevice(id: 2, uid: "in", name: "MacBook Pro Microphone"))
            for (name, access, chosen) in [("audio", MicAccess.authorized, "usb"), ("audio-denied", .denied, "usb"), ("audio-unplugged", .authorized, "gone")] {
                let s = AppSettings(defaults: try XCTUnwrap(UserDefaults(suiteName: "shots-\(UUID().uuidString)")))
                s.inputDeviceUID = chosen; s.inputDeviceName = chosen == "gone" ? "USB Audio Device" : nil
                let meter = MicMeter(settings: s, access: { access }, devices: { mics }, makeCapture: { _ in ToneSource() }, reciting: { false })
                for _ in 0..<15 { await meter.tick(visible: true) }
                try shot(name, AudioPane(settings: s, meter: meter, modelBytes: 624_065_675, live: false).padding(.horizontal, 40).padding(.vertical, 24), language, size: CGSize(width: 570, height: 480))
            }
            try shot("appearance", AppearancePane(settings: looks).padding(.horizontal, 40).padding(.vertical, 24), language, size: CGSize(width: 570, height: 480))
            try shot("about", AboutPane().padding(.horizontal, 40).padding(.vertical, 24), language, size: CGSize(width: 570, height: 480))
            try shot("credits", CreditsSheet(close: {}), language, size: CGSize(width: 440, height: 460))
            looks.appearance = .system
            try shot("appearance-system", AppearancePane(settings: looks).padding(.horizontal, 40).padding(.vertical, 24), language, size: CGSize(width: 570, height: 560))
            let states = ["md-word-003": 2, "md-word-007": 4, "md-word-012": 7, "md-word-015": 5, "md-word-017": 6, "md-word-018": 6, "md-word-019": 3]
            for shade in PageShade.allCases where shade.isLight != dark {
                let page = PageCanvas(scene: try XCTUnwrap(PageScenes.scene(page: 1)), page: 1, opener: true, states: states, shade: shade).background(shade.background)
                try shot("page-\(shade.rawValue)", page, language, size: CGSize(width: 520, height: 760))
            }
            let m = try model()
            try shot("sheet-everything", DeleteSheet(kind: .everything, summary: DataSummary(storage: m.storage, language: language, locale: language.locale), language: language, onExport: {}, onDelete: { _ in }, onCancel: {}), language, size: CGSize(width: 400, height: 230))
        }
    }
}
#endif
