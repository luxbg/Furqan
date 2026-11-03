import XCTest
import AVFoundation
@testable import Quran

final class SessionRecorderTests: XCTestCase {
    private var base: URL!
    private var folder: URL!

    override func setUpWithError() throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("rec-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        folder = try RecordingStore.folder(base: base)
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: base) }

    private func tone(seconds: Double) -> [Float] {
        (0..<Int(seconds * 16_000)).map { 0.3 * sin(Float($0) * 0.1) }
    }
    private func perms(_ url: URL) throws -> Int { (try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as! NSNumber).intValue }

    func testWritesMonoM4aWithDurationAndPrivatePerms() throws {
        let r = try SessionRecorder(folder: folder)
        let audio = tone(seconds: 2)
        for i in stride(from: 0, to: audio.count, by: 4_800) { r.append(Array(audio[i..<min(i + 4_800, audio.count)]), start: i) }
        let rec = try r.finish()
        XCTAssertEqual(rec.seconds, 2, accuracy: 0.001)
        let url = try RecordingStore.resolve(rec.audioPath, in: folder)
        XCTAssertEqual(url.pathExtension, "m4a")
        let f = try AVAudioFile(forReading: url)
        XCTAssertEqual(f.fileFormat.channelCount, 1)
        XCTAssertEqual(Double(f.length) / f.fileFormat.sampleRate, 2, accuracy: 0.15) // AAC priming/padding
        XCTAssertEqual(try perms(url), 0o600)
        XCTAssertEqual(try perms(folder), 0o700)
        XCTAssertEqual(folder.deletingLastPathComponent().resolvingSymlinksInPath().path, base.appendingPathComponent(Bundle.main.bundleIdentifier ?? "Furqan").resolvingSymlinksInPath().path)
    }

    func testGapIsFilledWithSilence() throws {
        let r = try SessionRecorder(folder: folder)
        r.append(tone(seconds: 1), start: 0)
        r.append(tone(seconds: 1), start: 48_000) // 2 s missing
        XCTAssertEqual(try r.finish().seconds, 4, accuracy: 0.001)
    }

    func testOutOfOrderSurfacesAndDeletesPartialFile() throws {
        let r = try SessionRecorder(folder: folder)
        r.append(tone(seconds: 1), start: 0)
        r.append(tone(seconds: 1), start: 100)
        XCTAssertThrowsError(try r.finish())
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), [])
    }

    func testEmptyRecordingThrows() throws {
        XCTAssertThrowsError(try SessionRecorder(folder: folder).finish())
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), [])
    }

    func testMissingFolderThrows() {
        XCTAssertThrowsError(try SessionRecorder(folder: base.appendingPathComponent("nope")))
    }

    func testDiscardDeletes() throws {
        let r = try SessionRecorder(folder: folder)
        r.append(tone(seconds: 1), start: 0)
        r.discard()
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), [])
    }

    func testResolveStaysInsideFolder() throws {
        XCTAssertNoThrow(try RecordingStore.resolve("session-1.m4a", in: folder))
        for bad in ["", ".", "..", "../x.m4a", "a/b.m4a", "/etc/passwd", folder.appendingPathComponent("x.m4a").path] {
            XCTAssertThrowsError(try RecordingStore.resolve(bad, in: folder), bad)
        }
        let outside = base.appendingPathComponent("outside.m4a")
        try Data([1]).write(to: outside)
        try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("link.m4a"), withDestinationURL: outside)
        XCTAssertThrowsError(try RecordingStore.resolve("link.m4a", in: folder))
        XCTAssertThrowsError(try RecordingStore.delete("link.m4a", in: folder))
        XCTAssertTrue(FileManager.default.fileExists(atPath: outside.path))
    }

    func testDeleteMissingFileIsNotAnError() throws {
        XCTAssertNoThrow(try RecordingStore.delete("gone.m4a", in: folder))
    }

    func testPurgeOldOnlyAndClearAudioPath() throws {
        let old = folder.appendingPathComponent("old.m4a"), new = folder.appendingPathComponent("new.m4a")
        try Data([1]).write(to: old); try Data([1]).write(to: new)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-40 * 86_400)], ofItemAtPath: old.path)
        XCTAssertEqual(try RecordingStore.purge(olderThanDays: 30, in: folder), ["old.m4a"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: old.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: new.path))
        XCTAssertThrowsError(try RecordingStore.purge(olderThanDays: 0, in: folder))

        let store = try SessionStore(path: ":memory:")
        let id = try store.save(SessionRecord(date: Date(), firstFlat: 0, lastFlat: 0, firstPage: 1, lastPage: 1, accuracy: 1, durationSeconds: 1, audioPath: "old.m4a"))
        try store.clearAudioPath("old.m4a")
        XCTAssertNil(try store.session(id: id)?.audioPath)
    }
}
