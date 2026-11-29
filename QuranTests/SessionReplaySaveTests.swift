import XCTest
@testable import Quran

/// Opt-in, needs the models. Runs a recording through the real `RecitationSession` (file source, no microphone, no window),
/// presses Done, and expects the session saved to an in-memory store. Read the file in place; nothing is written.
///   TEST_RUNNER_QURAN_REPLAY_FILE=<audio> xcodebuild test -only-testing:QuranTests/SessionReplaySaveTests ...
@MainActor
final class SessionReplaySaveTests: XCTestCase {
    private final class Box: @unchecked Sendable {
        let store = try! SessionStore(path: ":memory:")
        var outcome: SessionSaveOutcome?
    }

    func testRecordingIsSavedAfterDone() async throws {
        let path = ProcessInfo.processInfo.environment["QURAN_REPLAY_FILE"] ?? ""
        try XCTSkipIf(path.isEmpty, "set QURAN_REPLAY_FILE")
        let speed = 4.0
        let source = try FileAudioSource(url: URL(fileURLWithPath: path), speed: speed)
        let seconds = Double(try WAVLoader.load(url: URL(fileURLWithPath: path)).count) / 16_000
        let state = RecitationBarState(), box = Box()
        let saving = SessionSaving(state: state, makeStore: { box.store }, discard: { _ in })
        let session = RecitationSession(audio: source, barState: state, recordingFolder: { nil })
        let finished = expectation(description: "finished")
        session.onFinished = { f in
            box.outcome = SessionSaveOutcome.persist(f, database: RecitationResources.database(), makeStore: { box.store }, discard: { _ in })
            finished.fulfill()
        }
        session.start()
        for _ in 0..<600 where !state.isRecording { try await Task.sleep(for: .milliseconds(100)) }
        XCTAssertTrue(state.isRecording, "the session never started")
        try await Task.sleep(for: .seconds(seconds / speed + 1))  // the whole recording has been fed
        state.endRecording(); saving.begin(); session.stop()
        await fulfillment(of: [finished], timeout: 60)
        guard case .saved(let record, _)? = box.outcome else { return XCTFail("not saved: \(String(describing: box.outcome))") }
        XCTAssertGreaterThan(record.words.count, 0)
        XCTAssertEqual(try box.store.sessions().count, 1)
        print("[replay-save] words \(record.words.count) mistakes \(record.mistakes.count) accuracy \(record.accuracy)")
    }
}
