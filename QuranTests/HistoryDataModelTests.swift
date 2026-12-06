import XCTest
import SwiftUI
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

    func testExportWritesTheFileWithSessionLength() throws {
        let (model, _, dir) = try make()
        let url = dir.appendingPathComponent("out.json")
        model.export(to: url)
        XCTAssertNil(model.failure)
        let text = String(decoding: try Data(contentsOf: url), as: UTF8.self)
        XCTAssertTrue(text.contains("\"sessions\""))
        XCTAssertTrue(text.contains("\"durationSeconds\" : 30"), "the saved length (30 s) is in the file")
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
        XCTAssertEqual(ReadingPane.brightnessRange.lowerBound, PageBrightness.minimum, "the page cannot be dimmed to nothing")
    }

    // MARK: Shorter history period asks first

    private func retentionSetup(oldAudio: Bool = true) throws -> (HistoryDataModel, SessionStore, AppSettings, URL) {
        var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let (model, store, dir) = try make(audio: [])
        model.now = { now }; model.calendar = c
        func add(_ daysAgo: Int, audio: String?) throws {
            if let audio { try Data(count: 10).write(to: dir.appendingPathComponent(audio)) }
            try store.save(SessionRecord(date: now.addingTimeInterval(-Double(daysAgo) * 86_400), firstFlat: 1, lastFlat: 5, firstPage: 1, lastPage: 1, accuracy: 0.9, durationSeconds: 1,
                                         audioPath: audio, words: (1...5).map { WordResult(flat: $0, outcome: .correct) }, mistakes: []))
        }
        try add(200, audio: oldAudio ? "old1.m4a" : nil); try add(120, audio: nil); try add(10, audio: "new.m4a")
        let suite = "ret-\(UUID().uuidString)", defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        return (model, store, AppSettings(defaults: defaults), dir)
    }

    func testShorterPeriodWaitsForConfirmation() throws {
        let (model, store, settings, dir) = try retentionSetup()
        model.chooseHistoryRetention(90, settings: settings)
        XCTAssertEqual(model.pendingRetention, HistoryDataModel.RetentionChange(days: 90, sessions: 2, recordings: 1), "the count comes from the stats layer")
        XCTAssertNil(settings.keepHistoryDays, "nothing is saved yet")
        XCTAssertEqual(try store.sessions().count, 3, "nothing is deleted on a selection")
        model.cancelRetention()
        XCTAssertNil(model.pendingRetention); XCTAssertNil(settings.keepHistoryDays)
        XCTAssertEqual(try store.sessions().count, 3); XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("old1.m4a").path))
    }

    func testConfirmDeletesExactlyTheCountAndSaves() throws {
        let (model, store, settings, dir) = try retentionSetup()
        model.chooseHistoryRetention(90, settings: settings)
        model.confirmRetention(settings: settings)
        XCTAssertEqual(settings.keepHistoryDays, 90); XCTAssertNil(model.pendingRetention)
        XCTAssertEqual(try store.sessions().count, 1, "the 2 older sessions went, the recent one stayed")
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("old1.m4a").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("new.m4a").path))
    }

    func testConfirmRecountsAndShowsTheNewCountInsteadOfDeleting() throws {
        let (model, store, settings, dir) = try retentionSetup()
        model.chooseHistoryRetention(90, settings: settings)
        XCTAssertEqual(model.pendingRetention?.sessions, 2)
        try store.save(SessionRecord(date: Date(timeIntervalSince1970: 1_800_000_000 - 100 * 86_400), firstFlat: 1, lastFlat: 5, firstPage: 1, lastPage: 1, accuracy: 0.9, durationSeconds: 1,
                                     audioPath: nil, words: (1...5).map { WordResult(flat: $0, outcome: .correct) }, mistakes: []))   // another old one lands while the sheet is open
        model.confirmRetention(settings: settings)
        XCTAssertEqual(model.pendingRetention, HistoryDataModel.RetentionChange(days: 90, sessions: 3, recordings: 1), "the sheet now shows what would really go")
        XCTAssertEqual(try store.sessions().count, 4, "nothing was deleted on the stale count")
        XCTAssertNil(settings.keepHistoryDays)
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("old1.m4a").path))
        model.confirmRetention(settings: settings)                          // a second yes on the new count deletes exactly that
        XCTAssertEqual(try store.sessions().count, 1); XCTAssertEqual(settings.keepHistoryDays, 90)
    }

    func testConfirmWhenNothingIsOldAnymoreJustSaves() throws {
        let (model, store, settings, _) = try retentionSetup()
        model.chooseHistoryRetention(90, settings: settings)
        for s in try store.sessions() where s.date < Date(timeIntervalSince1970: 1_800_000_000 - 90 * 86_400) { try store.delete(id: s.id) }
        model.confirmRetention(settings: settings)
        XCTAssertNil(model.pendingRetention); XCTAssertEqual(settings.keepHistoryDays, 90)
        XCTAssertEqual(try store.sessions().count, 1)
    }

    func testLongerOrForeverNeedsNoConfirmation() throws {
        let (model, store, settings, _) = try retentionSetup()
        settings.keepHistoryDays = 90
        model.chooseHistoryRetention(365, settings: settings)
        XCTAssertNil(model.pendingRetention); XCTAssertEqual(settings.keepHistoryDays, 365)
        model.chooseHistoryRetention(nil, settings: settings)
        XCTAssertNil(model.pendingRetention); XCTAssertNil(settings.keepHistoryDays)
        XCTAssertEqual(try store.sessions().count, 3)
    }

    func testShorterPeriodThatDeletesNothingJustApplies() throws {
        let (model, store, settings, _) = try retentionSetup()
        model.chooseHistoryRetention(365, settings: settings)
        XCTAssertNil(model.pendingRetention); XCTAssertEqual(settings.keepHistoryDays, 365)
        XCTAssertEqual(try store.sessions().count, 3)
    }

    // MARK: Brightness

    func testBrightnessFloorIsOneValueEverywhere() {
        XCTAssertEqual(PageBrightness.effective(0), 0.1); XCTAssertEqual(PageBrightness.effective(-3), 0.1); XCTAssertEqual(PageBrightness.effective(0.6), 0.6)
        XCTAssertEqual(PageBrightness.effective(7), 1)
        XCTAssertEqual(PageBrightness.dimOpacity(0), 0.9, accuracy: 1e-9, "stored 0 dims as the 10% it shows")
        XCTAssertEqual(PageBrightness.dimOpacity(1), 0)
    }

    #if os(macOS)
    /// The dimmer really darkens what is under it (a native page is a Canvas, so a filter on it is not enough).
    func testDimmerDarkensThePage() throws {
        func grey(_ b: Double) throws -> Double {
            let r = ImageRenderer(content: ZStack { Color.white; PageDimmer(brightness: b) }.frame(width: 8, height: 8)); r.scale = 1
            let rep = NSBitmapImageRep(cgImage: try XCTUnwrap(r.cgImage))
            return Double(try XCTUnwrap(rep.colorAt(x: 4, y: 4)?.usingColorSpace(.sRGB)).redComponent)
        }
        XCTAssertEqual(try grey(1), 1, accuracy: 0.01)
        let half = try grey(0.5), floor = try grey(0)  // blended in the renderer's colour space, so not exactly linear
        XCTAssertTrue((0.4...0.65).contains(half), "\(half)"); XCTAssertLessThan(floor, 0.2); XCTAssertLessThan(floor, half)
    }
    #endif
}
