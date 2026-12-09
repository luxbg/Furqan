import Testing
@testable import Quran

/// Marking a red word correct while reciting (#211): the pill follows; the tracker's snapshot is never touched.
@MainActor
struct LiveMarkCorrectTests {
    @Test func pillCountsAMarkedWordAsRight() {
        var s = TrackerSnapshot()
        s.committed.revealed = [1, 2, 3, 4]
        s.committed.mistakeWords = [3]
        let state = RecitationBarState()
        state.tracking = s
        #expect(state.displayStats.percent == 75 && state.displayStats.mistakes == 1)
        state.markedCorrect = [3, 99]  // 99 is not a mistake: ignored
        #expect(state.displayStats.percent == 100 && state.displayStats.mistakes == 0)
        #expect(state.tracking == s)
        state.markedCorrect = []  // undo
        #expect(state.displayStats.percent == 75 && state.displayStats.mistakes == 1)
    }
}
