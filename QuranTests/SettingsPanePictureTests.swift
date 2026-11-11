import XCTest
import SwiftUI
@testable import Quran

/// Review pictures of the History and data and Reading panes, English and Arabic; written only when QURAN_SHOT_DIR is set.
@MainActor
final class SettingsPanePictureTests: XCTestCase {
    private func shot(_ name: String, _ view: some View, _ language: AppLanguage, size: CGSize) throws {
        guard let dir = ProcessInfo.processInfo.environment["QURAN_SHOT_DIR"] else { throw XCTSkip("QURAN_SHOT_DIR not set") }
        let root = view.environment(\.locale, language.locale).environment(\.layoutDirection, language.layoutDirection)
            .frame(width: size.width, height: size.height, alignment: .topLeading).background(Theme.background).preferredColorScheme(.dark)
        let host = NSHostingView(rootView: root)
        host.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name)-\(language.rawValue).png"))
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

    func testPanePictures() throws {
        guard ProcessInfo.processInfo.environment["QURAN_SHOT_DIR"] != nil else { throw XCTSkip("QURAN_SHOT_DIR not set") }  // before anything is built
        for language in AppLanguage.allCases {
            let size = CGSize(width: 570, height: 760)
            try shot("history-data", HistoryDataPane(model: try model()).padding(.horizontal, 40).padding(.vertical, 24), language, size: CGSize(width: 570, height: 880))
            try shot("reading", ReadingPane().padding(.horizontal, 40).padding(.vertical, 24), language, size: size)
            let m = try model()
            try shot("sheet-everything", DeleteSheet(kind: .everything, summary: DataSummary(storage: m.storage, language: language, locale: language.locale), language: language, onExport: {}, onDelete: { _ in }, onCancel: {}), language, size: CGSize(width: 400, height: 230))
        }
    }
}
