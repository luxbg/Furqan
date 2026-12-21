import XCTest
@testable import Quran

final class MistakeAlertTests: XCTestCase {
    private func snapshot(committed: Set<Int>, live: Set<Int> = [], hinted: Set<Int> = [], phase: TrackerPhase = .tracking) -> TrackerSnapshot {
        var s = TrackerSnapshot()
        s.phase = phase
        s.committed.mistakeWords = committed.union(hinted)  // as the tracker publishes it
        for f in live { s.statuses[f] = .mistakeLive }
        for f in committed { s.statuses[f] = .mistakeCommitted }
        for f in hinted { s.statuses[f] = .hinted }
        return s
    }

    func testOnlyANewCommittedMistakeFires() {
        var gate = MistakeAlertGate()
        XCTAssertFalse(gate.fires(snapshot(committed: [], live: [3])), "a provisional red seen once can still clear")
        XCTAssertFalse(gate.fires(snapshot(committed: [], live: [])), "it cleared")
        XCTAssertFalse(gate.fires(snapshot(committed: [], live: [3])))
        XCTAssertTrue(gate.fires(snapshot(committed: [], live: [3])), "still red on the next update: sound now, no waiting for the commit")
        XCTAssertFalse(gate.fires(snapshot(committed: [3])), "and not again when it commits")
        gate = MistakeAlertGate()
        XCTAssertTrue(gate.fires(snapshot(committed: [3])))
        XCTAssertFalse(gate.fires(snapshot(committed: [3])), "once per word")
        XCTAssertTrue(gate.fires(snapshot(committed: [3, 4, 5])), "several skipped words are one alert")
        XCTAssertFalse(gate.fires(snapshot(committed: [3, 4, 5])))
    }

    func testCorrectedWordNeverAlerts() {
        var gate = MistakeAlertGate()
        XCTAssertFalse(gate.fires(snapshot(committed: [3]), corrected: [3]), "marked correct before it committed")
        XCTAssertFalse(gate.fires(snapshot(committed: [3])), "undo does not make it alert late")
        XCTAssertTrue(gate.fires(snapshot(committed: [3, 4]), corrected: [3]), "another word still does")
    }

    func testHintsAndTheEndAreSilent() {
        var gate = MistakeAlertGate()
        XCTAssertFalse(gate.fires(snapshot(committed: [], hinted: [7])))
        XCTAssertFalse(gate.fires(snapshot(committed: [8], phase: .finished)))
    }

    func testEverySoundIsBundled() throws {
        for sound in MistakeSound.allCases {
            let samples = try WAVLoader.load(url: XCTUnwrap(sound.url, sound.rawValue))
            XCTAssertGreaterThan(samples.count, 1_600, sound.rawValue)
            XCTAssertLessThan(samples.count, 16_000, sound.rawValue)
        }
    }

    func testSettingsStartOffAndPersist() {
        let name = "MistakeAlertTests", defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        defer { defaults.removePersistentDomain(forName: name) }
        let s = AppSettings(defaults: defaults)
        XCTAssertFalse(s.mistakeSoundOn)
        XCTAssertFalse(s.mistakeVibrate)
        XCTAssertFalse(s.mistakeHeadphonesOnly)
        XCTAssertEqual(s.mistakeSound, .bamboo)
        s.mistakeSoundOn = true
        s.mistakeSound = .echo
        s.mistakeVolume = 0
        let r = AppSettings(defaults: defaults)
        XCTAssertTrue(r.mistakeSoundOn)
        XCTAssertEqual(r.mistakeSound, .echo)
        XCTAssertEqual(r.mistakeVolume, 0.2)
    }
}
