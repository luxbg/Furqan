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

    func testWritesMonoM4aWithDurationAndPrivatePerms() async throws {
        let r = try SessionRecorder(folder: folder)
        let audio = tone(seconds: 2)
        for i in stride(from: 0, to: audio.count, by: 4_800) { r.append(Array(audio[i..<min(i + 4_800, audio.count)]), start: i) }
        let rec = try await r.finish()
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

    func testGapIsFilledWithSilence() async throws {
        let r = try SessionRecorder(folder: folder)
        r.append(tone(seconds: 1), start: 0)
        r.append(tone(seconds: 1), start: 48_000) // 2 s missing
        let rec = try await r.finish()
        XCTAssertEqual(rec.seconds, 4, accuracy: 0.001)
    }

    func testTrackerOffsetMatchesRecordingClockAfterGap() async throws {
        let recorder = try SessionRecorder(folder: folder)
        let start = Q.flat(32, 2)
        let words = (0..<3).map { word(Q.text(start + $0), 10 + $0) }
        recorder.append(tone(seconds: 1), start: 0)
        recorder.append(tone(seconds: 1), start: words[0].start) // starts at 3 s, after 2 s of silence
        let recording = try await recorder.finish()

        var tracker = RecitationTracker(reference: Q.reference)
        tracker.asr(ASRUpdate(windowID: 0, windowStart: 0, final: words, tentative: []))
        tracker.end()
        let record = try XCTUnwrap(SessionRecordBuilder.build(
            snapshot: tracker.snapshot, database: Q.database, date: Date(),
            duration: recording.seconds, audioPath: recording.audioPath
        ))
        let offset = try XCTUnwrap(record.words.first { $0.flat == start }?.audioOffset)
        XCTAssertEqual(offset, 3, accuracy: 0.001)

        let url = try RecordingStore.resolve(recording.audioPath, in: folder)
        let file = try AVAudioFile(forReading: url)
        let format = file.processingFormat
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1_600))
        func peak(at seconds: Double) throws -> Float {
            file.framePosition = AVAudioFramePosition(seconds * format.sampleRate)
            try file.read(into: buffer)
            let samples = try XCTUnwrap(buffer.floatChannelData)[0]
            return (0..<Int(buffer.frameLength)).map { abs(samples[$0]) }.max() ?? 0
        }
        // Leave room for AAC priming and compare file samples on either side of the onset.
        XCTAssertLessThan(try peak(at: offset - 0.2), 0.01)
        XCTAssertGreaterThan(try peak(at: offset + 0.2), 0.1)
    }

    func testOutOfOrderSurfacesAndDeletesPartialFile() async throws {
        let r = try SessionRecorder(folder: folder)
        r.append(tone(seconds: 1), start: 0)
        r.append(tone(seconds: 1), start: 100)
        await assertThrows { try await r.finish() }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), [])
    }

    func testAppendAfterFailureQueuesNothingAndKeepsPendingBalanced() async throws {
        let r = try SessionRecorder(folder: folder)
        r.append(tone(seconds: 1), start: 100) // start > written 0: pads silence, ok
        r.append(tone(seconds: 1), start: 0)   // out of order: fails
        await assertThrows { try await r.finish() }
        XCTAssertEqual(r.pendingSamples, 0)
        r.append(tone(seconds: 1), start: 0)   // after failure: dropped before the queue
        await assertThrows { try await r.finish() } // runs behind anything queued, so a stray decrement would show
        XCTAssertEqual(r.pendingSamples, 0)
        r.append([Float](repeating: 0, count: Int(SessionRecorder.maxPendingSeconds * 16_000) + 1), start: 0) // overflow path too
        XCTAssertEqual(r.pendingSamples, 0)
    }

    func testEmptyRecordingThrows() async throws {
        let r = try SessionRecorder(folder: folder)
        await assertThrows { try await r.finish() }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), [])
    }

    func testMissingFolderThrows() {
        XCTAssertThrowsError(try SessionRecorder(folder: base.appendingPathComponent("nope")))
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
        try RecordingStore.delete("link.m4a", in: folder) // removes the link, not its target
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("link.m4a").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: outside.path))
    }

    func testDeleteMissingFileIsNotAnError() throws {
        XCTAssertNoThrow(try RecordingStore.delete("gone.m4a", in: folder))
    }

    private func touch(_ name: String, daysOld: Double) throws {
        let url = folder.appendingPathComponent(name)
        try Data([1]).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-daysOld * 86_400)], ofItemAtPath: url.path)
    }
    private func exists(_ name: String) -> Bool { FileManager.default.fileExists(atPath: folder.appendingPathComponent(name).path) }

    func testSweepRetentionOrphansAndPartials() throws {
        try touch("old.m4a", daysOld: 40)                 // past retention
        try touch("kept.m4a", daysOld: 2)                 // referenced, young
        try touch("orphan.m4a", daysOld: 2)               // unreferenced, past grace
        try touch("fresh-orphan.m4a", daysOld: 0)         // unreferenced but within grace
        try touch("crash.partial.m4a", daysOld: 1)        // stale partial
        try touch("live.partial.m4a", daysOld: 0)         // may be recording now
        try touch("notes.txt", daysOld: 99)               // not ours
        let r = try RecordingStore.sweep(in: folder, referenced: ["old.m4a", "kept.m4a"], retentionDays: 30)
        XCTAssertEqual(Set(r.removed), ["old.m4a", "orphan.m4a", "crash.partial.m4a"])
        XCTAssertTrue(r.failed.isEmpty)
        for n in ["kept.m4a", "fresh-orphan.m4a", "live.partial.m4a", "notes.txt"] { XCTAssertTrue(exists(n), n) }
        XCTAssertThrowsError(try RecordingStore.sweep(in: folder, referenced: [], retentionDays: 0))
    }

    func testSweepContinuesPastAFailingFile() throws {
        try touch("a.m4a", daysOld: 5); try touch("b.m4a", daysOld: 5)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path) // unlink fails
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path) }
        let r = try RecordingStore.sweep(in: folder, referenced: [], retentionDays: nil)
        XCTAssertEqual(r.failed.count, 2)
        XCTAssertTrue(r.removed.isEmpty)
    }

    func testClearAudioPathAndAudioPaths() throws {
        let store = try SessionStore(path: ":memory:")
        let id = try store.save(SessionRecord(date: Date(), firstFlat: 0, lastFlat: 0, firstPage: 1, lastPage: 1, accuracy: 1, durationSeconds: 1, audioPath: "old.m4a"))
        XCTAssertEqual(try store.audioPaths(), ["old.m4a"])
        try store.clearAudioPath("old.m4a")
        XCTAssertNil(try store.session(id: id)?.audioPath)
        XCTAssertEqual(try store.audioPaths(), [])
    }

    func testFolderIsExcludedFromBackupAndRetightened() throws {
        XCTAssertEqual(try folder.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
        _ = try RecordingStore.folder(base: base)
        XCTAssertEqual(try perms(folder), 0o700)
    }

    func testSymlinkedFolderWorks() async throws {
        let link = FileManager.default.temporaryDirectory.appendingPathComponent("rec-link-\(UUID().uuidString)")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: base)
        defer { try? FileManager.default.removeItem(at: link) }
        let viaLink = try RecordingStore.folder(base: link)
        let r = try SessionRecorder(folder: viaLink)
        r.append(tone(seconds: 1), start: 0)
        let rec = try await r.finish()
        XCTAssertTrue(FileManager.default.fileExists(atPath: try RecordingStore.resolve(rec.audioPath, in: viaLink).path))
        XCTAssertEqual(try perms(folder), 0o700)
    }

    func testPartialFileUntilFinish() async throws {
        let r = try SessionRecorder(folder: folder)
        r.append(tone(seconds: 1), start: 0)
        let during = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        XCTAssertEqual(during.count, 1)
        XCTAssertTrue(during[0].hasSuffix(RecordingStore.partialSuffix))
        let rec = try await r.finish()
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), [rec.audioPath])
    }

    func testBacklogOverflowFailsLoudly() async throws {
        let r = try SessionRecorder(folder: folder)
        r.append([Float](repeating: 0, count: Int(SessionRecorder.maxPendingSeconds * 16_000) + 1), start: 0)
        await assertThrows { try await r.finish() }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), [])
    }

    // MARK: session wiring (SessionRecording)

    func testRecordingOffWritesNothingAndReportsNil() async throws {
        let rec = await SessionRecording(folder: { nil })
        rec.append(tone(seconds: 1), start: 0)
        let result = await rec.finish()
        XCTAssertNil(result)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), [])
    }

    func testRecordingOnReportsFile() async throws {
        let rec = await SessionRecording(folder: { self.folder })
        rec.append(tone(seconds: 1), start: 0)
        let result = await rec.finish()
        let recording = try XCTUnwrap(result).get()
        XCTAssertEqual(recording.seconds, 1, accuracy: 0.001)
        XCTAssertNoThrow(try RecordingStore.resolve(recording.audioPath, in: folder))
    }

    func testRecordingOpenFailureIsReported() async throws {
        let missing = base.appendingPathComponent("nope")
        let rec = await SessionRecording(folder: { missing })
        rec.append(tone(seconds: 1), start: 0)
        let result = await rec.finish()
        guard case .failure = try XCTUnwrap(result) else { return XCTFail("expected failure") }
        struct Boom: Error {}
        let rec2 = await SessionRecording(folder: { throw Boom() })
        let result2 = await rec2.finish()
        guard case .failure(let e) = try XCTUnwrap(result2) else { return XCTFail("expected failure") }
        XCTAssertTrue(e is Boom)
    }

    func testRealFolderIsOffLimitsUnderTest() throws {
        XCTAssertTrue(RecordingStore.underTest)
        XCTAssertThrowsError(try RecordingStore.folder())
        XCTAssertThrowsError(try RecordingStore.defaultFolder(keep: true))
        XCTAssertNil(try RecordingStore.defaultFolder(keep: false))
        RecordingStore.sweepInBackground() // no-op under test; must not touch the real history or folder
    }

    func testSweepAndClearClearsRowsAndContinuesPastFailures() throws {
        try touch("a.m4a", daysOld: 5); try touch("b.m4a", daysOld: 5); try touch("c.m4a", daysOld: 5)
        let store = try SessionStore(path: ":memory:")
        for n in ["a.m4a", "b.m4a", "c.m4a"] {
            try store.save(SessionRecord(date: Date(), firstFlat: 0, lastFlat: 0, firstPage: 1, lastPage: 1, accuracy: 1, durationSeconds: 1, audioPath: n))
        }
        var cleared: [String] = []
        struct Boom: Error {}
        let failed = try RecordingStore.sweepAndClear(in: folder, store: store, retentionDays: 1) { name in
            if name == "a.m4a" || (cleared.isEmpty && name == "b.m4a") { throw Boom() }
            cleared.append(name); try store.clearAudioPath(name)
        }
        XCTAssertEqual(failed.count, 2) // one failure did not stop the rest
        XCTAssertEqual(cleared.count, 1)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), [])
        // default clear path
        try touch("d.m4a", daysOld: 5)
        let id = try store.save(SessionRecord(date: Date(), firstFlat: 0, lastFlat: 0, firstPage: 1, lastPage: 1, accuracy: 1, durationSeconds: 1, audioPath: "d.m4a"))
        XCTAssertTrue(try RecordingStore.sweepAndClear(in: folder, store: store, retentionDays: 1).isEmpty)
        XCTAssertNil(try store.session(id: id)?.audioPath)
    }

    func testSweepClearsRowsWhoseFileIsMissing() throws {
        let store = try SessionStore(path: ":memory:")
        let id = try store.save(SessionRecord(date: Date(), firstFlat: 0, lastFlat: 0, firstPage: 1, lastPage: 1, accuracy: 1, durationSeconds: 1, audioPath: "gone.m4a"))
        try touch("here.m4a", daysOld: 0)
        let kept = try store.save(SessionRecord(date: Date(), firstFlat: 0, lastFlat: 0, firstPage: 1, lastPage: 1, accuracy: 1, durationSeconds: 1, audioPath: "here.m4a"))
        XCTAssertTrue(try RecordingStore.sweepAndClear(in: folder, store: store, retentionDays: nil).isEmpty)
        XCTAssertNil(try store.session(id: id)?.audioPath)
        XCTAssertEqual(try store.session(id: kept)?.audioPath, "here.m4a")
    }

    func testFailedClearIsRetriedBySweep() throws {
        try touch("a.m4a", daysOld: 5)
        let store = try SessionStore(path: ":memory:")
        let id = try store.save(SessionRecord(date: Date(), firstFlat: 0, lastFlat: 0, firstPage: 1, lastPage: 1, accuracy: 1, durationSeconds: 1, audioPath: "a.m4a"))
        struct Boom: Error {}
        let failed = try RecordingStore.sweepAndClear(in: folder, store: store, retentionDays: 1) { _ in throw Boom() }
        XCTAssertEqual(failed.count, 1)
        XCTAssertEqual(try store.session(id: id)?.audioPath, "a.m4a") // file gone, row still linked
        XCTAssertTrue(try RecordingStore.sweepAndClear(in: folder, store: store, retentionDays: 1).isEmpty) // next sweep reconciles
        XCTAssertNil(try store.session(id: id)?.audioPath)
    }

    func testSweepWithRecordingsOffDoesNotCreateFolder() throws {
        let fresh = FileManager.default.temporaryDirectory.appendingPathComponent("rec-fresh-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: fresh) }
        let off = try RecordingStore.sweepNow(keep: false, retentionDays: 30, base: fresh) { try SessionStore(path: ":memory:") }
        XCTAssertTrue(off.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fresh.path))
        XCTAssertNil(try RecordingStore.existingFolder(base: fresh))
        // off but folder exists (earlier recordings): still swept
        let dir = try RecordingStore.folder(base: fresh)
        try Data([1]).write(to: dir.appendingPathComponent("old.m4a"))
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-5 * 86_400)], ofItemAtPath: dir.appendingPathComponent("old.m4a").path)
        _ = try RecordingStore.sweepNow(keep: false, retentionDays: 1, base: fresh) { try SessionStore(path: ":memory:") }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path), [])
        // on: folder is created
        let on = FileManager.default.temporaryDirectory.appendingPathComponent("rec-on-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: on) }
        _ = try RecordingStore.sweepNow(keep: true, retentionDays: 30, base: on) { try SessionStore(path: ":memory:") }
        XCTAssertNotNil(try RecordingStore.existingFolder(base: on))
    }

    func testRecordingsOffNoFolderStillReconcilesRows() throws {
        let fresh = FileManager.default.temporaryDirectory.appendingPathComponent("rec-none-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: fresh) }
        let store = try SessionStore(path: ":memory:")
        let id = try store.save(SessionRecord(date: Date(), firstFlat: 0, lastFlat: 0, firstPage: 1, lastPage: 1, accuracy: 1, durationSeconds: 1, audioPath: "gone.m4a"))
        XCTAssertTrue(try RecordingStore.sweepNow(keep: false, retentionDays: 30, base: fresh) { store }.isEmpty)
        XCTAssertNil(try store.session(id: id)?.audioPath)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fresh.path))
    }

    func testUnlinkedRecordingSurvivesGraceThenIsSwept() throws {
        // Until onRecording is wired (#29, #32) nothing links a recording to a row, so it is swept after the grace.
        XCTAssertEqual(RecordingStore.orphanGrace, 86_400)
        try touch("unlinked.m4a", daysOld: 0.9)
        var r = try RecordingStore.sweep(in: folder, referenced: [], retentionDays: nil)
        XCTAssertTrue(r.removed.isEmpty)
        r = try RecordingStore.sweep(in: folder, referenced: [], retentionDays: nil, now: Date().addingTimeInterval(3 * 3_600))
        XCTAssertEqual(r.removed, ["unlinked.m4a"])
    }

    func testWaitUntilFinishedTimesOutLeavingPartialForSweep() async throws {
        let rec = await SessionRecording(folder: { self.folder })
        rec.append(tone(seconds: 1), start: 0)
        XCTAssertFalse(rec.waitUntilFinished(timeout: 0.05)) // quit before finalising
        let left = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        XCTAssertEqual(left.count, 1)
        XCTAssertTrue(left[0].hasSuffix(RecordingStore.partialSuffix))
        let swept = try RecordingStore.sweep(in: folder, referenced: [], retentionDays: nil, partialGrace: -1)
        XCTAssertEqual(swept.removed, left)
        await rec.finishAndReport(to: nil)
        XCTAssertTrue(rec.waitUntilFinished(timeout: 1))
        XCTAssertTrue(rec.waitUntilFinished(timeout: 1)) // stays finished
    }

    func testFinishAndReportDeliversResult() async throws {
        let got = Box()
        let on = await SessionRecording(folder: { self.folder })
        on.append(tone(seconds: 1), start: 0)
        await on.finishAndReport { got.set($0) }
        guard case .success(let rec)? = got.value else { return XCTFail("expected success") }
        XCTAssertEqual(rec.seconds, 1, accuracy: 0.001)

        let off = await SessionRecording(folder: { nil })
        await off.finishAndReport { got.set($0) }
        XCTAssertNil(got.value)
        XCTAssertTrue(got.called == 2)

        let bad = await SessionRecording(folder: { self.base.appendingPathComponent("nope") })
        await bad.finishAndReport { got.set($0) }
        guard case .failure? = got.value else { return XCTFail("expected failure") }
        await bad.finishAndReport(to: nil) // no listener is fine
    }

    private final class Box: @unchecked Sendable {
        var value: Result<Recording, Error>?; var called = 0
        func set(_ v: Result<Recording, Error>?) { value = v; called += 1 }
    }

    private func assertThrows(_ f: () async throws -> some Any, file: StaticString = #filePath, line: UInt = #line) async {
        do { _ = try await f(); XCTFail("expected throw", file: file, line: line) } catch {}
    }
}
