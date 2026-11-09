import Foundation
import Testing
@testable import Quran

@MainActor
struct StallNudgeTests {
    private final class Clock { var now: TimeInterval = 1000 }

    private func recording(_ clock: Clock, phase: TrackerPhase = .tracking) -> RecitationBarState {
        let state = RecitationBarState()
        state.clock = { clock.now }
        var snapshot = TrackerSnapshot(); snapshot.phase = phase
        state.tracking = snapshot
        state.startRecording(settings: AppSettings(defaults: UserDefaults(suiteName: "StallNudgeTests.\(UUID().uuidString)")!))
        state.showsWholePage = false
        return state
    }

    @Test func dueOnlyAfterTheDelayOfQuiet() {
        var nudge = StallNudge()
        #expect(!nudge.isDue(at: 5000))  // not started
        nudge.restart(at: 100)
        #expect(!nudge.isDue(at: 100 + StallNudge.silenceDelay - 0.01))
        #expect(nudge.isDue(at: 100 + StallNudge.silenceDelay))
        nudge.restart(at: 105)
        #expect(!nudge.isDue(at: 100 + StallNudge.silenceDelay))
        nudge.stop()
        #expect(!nudge.isDue(at: 9999))
    }

    @Test func appearsAfterTheDelayAndSpeechDismissesIt() {
        let clock = Clock(), state = recording(clock)
        clock.now += StallNudge.silenceDelay - 1; state.updateStallNudge()
        #expect(!state.stallNudgeVisible)
        clock.now += 1; state.updateStallNudge()
        #expect(state.stallNudgeVisible)
        state.speechHeard()
        #expect(!state.stallNudgeVisible)
        clock.now += StallNudge.silenceDelay - 0.5; state.updateStallNudge()
        #expect(!state.stallNudgeVisible)  // the quiet period began again at the speech
        clock.now += 0.5; state.updateStallNudge()
        #expect(state.stallNudgeVisible)
    }

    @Test func tappingTheEyeDismissesItAndTheWholePageKeepsItAway() {
        let clock = Clock(), state = recording(clock)
        clock.now += StallNudge.silenceDelay; state.updateStallNudge()
        #expect(state.stallNudgeVisible)
        state.toggleEye(hintFor: .seconds(60))  // page now shown
        #expect(!state.stallNudgeVisible)
        clock.now += StallNudge.silenceDelay * 3; state.updateStallNudge()
        #expect(!state.stallNudgeVisible, "the whole page is showing: nothing to point at")
        state.toggleEye(hintFor: .seconds(60))  // hidden again: a fresh quiet period
        clock.now += StallNudge.silenceDelay - 1; state.updateStallNudge()
        #expect(!state.stallNudgeVisible)
        clock.now += 1; state.updateStallNudge()
        #expect(state.stallNudgeVisible)
    }

    @Test func neverBeforeTrackingOrOutsideASession() {
        let clock = Clock()
        let locating = recording(clock, phase: .locating)
        clock.now += 60; locating.updateStallNudge()
        #expect(!locating.stallNudgeVisible)
        let tracking = recording(clock)
        clock.now += 60; tracking.updateStallNudge()
        #expect(tracking.stallNudgeVisible)
        tracking.endRecording()
        #expect(!tracking.stallNudgeVisible)
        clock.now += 60; tracking.updateStallNudge()
        #expect(!tracking.stallNudgeVisible)
    }

    @Test func neverTouchesTheScore() {
        let clock = Clock(), state = recording(clock)
        let before = (state.tracking, state.displayStats.percent, state.displayStats.mistakes)
        clock.now += 60; state.updateStallNudge()
        #expect(state.stallNudgeVisible)
        state.speechHeard()
        #expect(state.tracking == before.0 && state.displayStats.percent == before.1 && state.displayStats.mistakes == before.2)
    }
}
