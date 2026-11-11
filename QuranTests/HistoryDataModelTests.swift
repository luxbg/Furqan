import XCTest
@testable import Quran

/// The History and data pane's logic (#46, #47) and the Reading settings' wiring (#48). Temp folders and in-memory stores only.
@MainActor
final class HistoryDataModelTests: XCTestCase {
    private func folder() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("hdm-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    private func make(audio: [String] = ["a.m4a"]) throws -> (HistoryDataModel, SessionStore, URL) {
        let dir = try folder(), store = try SessionStore(path: ":memory:")
        for (i, name) in audio.enumerated() {
            try Data(count: 400).write(to: dir.appendingPathComponent(name))
            try store.save(SessionRecord(date: Date(timeIntervalSince1970: 1_700_000_000 + Double(i)), firstFlat: 1, lastFlat: 5, firstPage: 1, lastPage: 1, accuracy: 0.9, durationSeconds: 30,
                                         audioPath: name, words: (1...5).map { WordResult(flat: $0, outcome: .correct) }, mistakes: []))
        }
        return (HistoryDataModel(store: { store }, folder: { dir }, databaseURL: { nil }), store, dir)
    }

    func testRefreshReadsTheStorage() throws {
        let (model, _, _) = try make(audio: ["a.m4a", "b.m4a"])
        XCTAssertEqual(model.storage, HistoryData.Storage())
        model.refresh()
        XCTAssertEqual(model.storage.recordingCount, 2); XCTAssertEqual(model.storage.sessionCount, 2); XCTAssertEqual(model.storage.recordingBytes, 800)
    }

    /// Nothing is deleted without the tick, however the call is made.
    func testDeleteAllNeedsTheTick() throws {
        let (model, store, dir) = try make()
        model.deleteAll(acknowledged: false)
        XCTAssertEqual(try store.sessions().count, 1); XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("a.m4a").path))
        model.deleteAll(acknowledged: true)
        XCTAssertEqual(try store.sessions().count, 0); XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("a.m4a").path))
        XCTAssertEqual(model.storage.sessionCount, 0, "the pane's numbers follow"); XCTAssertNil(model.failure)
    }

    func testDeleteRecordingsKeepsHistory() throws {
        let (model, store, dir) = try make()
        model.deleteAllRecordings()
        XCTAssertEqual(try store.sessions().count, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("a.m4a").path))
        XCTAssertEqual(model.storage.recordingCount, 0); XCTAssertEqual(model.storage.sessionCount, 1)
    }

    func testExportWritesTheFileWithoutSessionLength() throws {
        let (model, _, dir) = try make()
        let url = dir.appendingPathComponent("out.json")
        model.export(to: url)
        XCTAssertNil(model.failure)
        let text = String(decoding: try Data(contentsOf: url), as: UTF8.self)
        XCTAssertTrue(text.contains("\"sessions\""))
        XCTAssertFalse(text.lowercased().contains("duration"))
        model.export(to: dir.appendingPathComponent("no/such/folder/out.json"))
        XCTAssertEqual(model.failure, .export, "an unwritable place is reported, not swallowed")
    }

    func testStoreThatCannotOpenReportsNothingToDelete() throws {
        struct Boom: Error {}
        let model = HistoryDataModel(store: { throw Boom() }, folder: { nil }, databaseURL: { nil })
        model.refresh(); XCTAssertEqual(model.storage, HistoryData.Storage())
        model.deleteAll(acknowledged: true); XCTAssertEqual(model.failure, .delete)
    }

    // MARK: Words

    func testSummaryWordsAndMeter() {
        let s = HistoryData.Storage(recordingBytes: 3000, historyBytes: 1000, recordingCount: 1, sessionCount: 2, since: nil)
        let en = DataSummary(storage: s, language: .english, locale: Locale(identifier: "en"))
        XCTAssertEqual(en.recordingsCount, "1 recording"); XCTAssertEqual(en.sessionsCount, "2 sessions")
        XCTAssertEqual(en.recordingShare, 0.75, accuracy: 1e-9)
        let ar = DataSummary(storage: HistoryData.Storage(recordingCount: 2), language: .arabic, locale: Locale(identifier: "ar"))
        XCTAssertTrue(ar.recordingsCount.contains("تسجيلان"), ar.recordingsCount)
        XCTAssertEqual(DataSummary(storage: HistoryData.Storage(), language: .english, locale: Locale(identifier: "en")).recordingShare, 0, "an empty meter is empty, not NaN")
    }

    // MARK: Reading wiring

    func testPageLayoutDecidesSinglePage() {
        XCTAssertTrue(PageLayout.auto.usesSinglePage(width: 600, autoBelow: 900)); XCTAssertFalse(PageLayout.auto.usesSinglePage(width: 1200, autoBelow: 900))
        XCTAssertTrue(PageLayout.onePage.usesSinglePage(width: 2000, autoBelow: 900), "one page even in a wide window")
        XCTAssertFalse(PageLayout.facing.usesSinglePage(width: 500, autoBelow: 900), "facing even in a narrow one")
    }

    func testReadingSettingsPersist() throws {
        let suite = "reading-\(UUID().uuidString)", defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let a = AppSettings(defaults: defaults)
        XCTAssertEqual(a.pageLayout, .auto); XCTAssertTrue(a.followCursor); XCTAssertEqual(a.brightness, 1)
        a.pageLayout = .facing; a.followCursor = false; a.brightness = 0.4
        let b = AppSettings(defaults: defaults)
        XCTAssertEqual(b.pageLayout, .facing); XCTAssertFalse(b.followCursor); XCTAssertEqual(b.brightness, 0.4)
        XCTAssertEqual(ReadingPane.brightnessRange.lowerBound, 0.1, "the page cannot be dimmed to nothing")
    }
}
