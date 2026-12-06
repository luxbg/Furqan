import XCTest
@testable import Quran

final class AudioInterruptionTests: XCTestCase {
    private final class FakeSource: AudioEventSource, @unchecked Sendable {
        var handler: (@Sendable (AudioEvent) -> Void)?
        var stopped = false
        func start(_ handler: @escaping @Sendable (AudioEvent) -> Void) { self.handler = handler }
        func stop() { stopped = true }
    }

    func testDecisions() {
        XCTAssertEqual(AudioInterruption.decide(.interruptionBegan), .paused)
        XCTAssertEqual(AudioInterruption.decide(.mediaServicesReset), .paused)
        XCTAssertEqual(AudioInterruption.decide(.engineConfigChanged), .paused)
        XCTAssertEqual(AudioInterruption.decide(.routeChanged(inputChanged: true)), .paused)
        XCTAssertEqual(AudioInterruption.decide(.enteredBackground), .leftScreen)
        XCTAssertNil(AudioInterruption.decide(.routeChanged(inputChanged: false)))   // speaker or headphone output only
        XCTAssertNil(AudioInterruption.decide(.interruptionEnded))
    }

    func testReportsOnlyTheFirstInterruption() {
        let source = FakeSource()
        var got: [AudioInterruption] = []
        let lock = NSLock()
        let guardian = InterruptionGuard(source: source) { lock.lock(); got.append($0); lock.unlock() }
        source.handler?(.routeChanged(inputChanged: false))
        XCTAssertEqual(got, [])
        source.handler?(.interruptionBegan)
        source.handler?(.engineConfigChanged)   // the echo of the same interruption
        source.handler?(.enteredBackground)
        XCTAssertEqual(got, [.paused])
        guardian.stop()
        XCTAssertTrue(source.stopped)
    }

    func testEachReasonHasAToastWithAnAction() {
        XCTAssertEqual(AudioInterruption.paused.failure, .interrupted)
        XCTAssertEqual(AudioInterruption.leftScreen.failure, .leftScreen)
        for f in [StartFailure.interrupted, .leftScreen] { XCTAssertEqual(f.action, .tryAgain) }
    }
}
