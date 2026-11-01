import XCTest
@testable import Quran

/// Synthesised 1 kHz tones: 16 samples a cycle, so a 25 ms frame holds whole cycles and its level is exact. Segment
/// lengths are multiples of the 10 ms hop, so frame edges line up with them. Every "no event" expectation sits beside
/// a real event in the same signal: a detector that finds nothing must not pass.
final class SilenceDetectorTests: XCTestCase {
    private let speech: Float = -15
    private let quiet: Float = -60
    /// Quiet lead-in fixes the floor at −60 dB for the next 4 s: it stays over 10% of the 5 s window.
    private let leadIn: [(Int, Float)] = [(1000, -60), (500, -15)]
    private let leadInEnd = 1500

    private func ms(_ value: Int) -> Sample { value * 16 }

    private func signal(_ segments: [(Int, Float)]) -> [Float] {
        var out: [Float] = []
        for (length, db) in segments {
            let amplitude = db <= -200 ? 0 : Float(2).squareRoot() * pow(10, db / 20)
            for _ in 0..<ms(length) {
                out.append(amplitude * sin(2 * .pi * Float(out.count % 16) / 16))
            }
        }
        return out
    }

    /// `length` ms flipping between two levels every 30 ms.
    private func flicker(_ length: Int, _ a: Float, _ b: Float) -> [(Int, Float)] {
        stride(from: 0, to: length, by: 30).enumerated().map { (30, $0.offset % 2 == 0 ? a : b) }
    }

    /// Events upserted by start, as the tracker sees them.
    private func run(_ samples: [Float], start: Sample = 0, chunk: Int = 800) -> [SilenceEvent] {
        var detector = SilenceDetector()
        var byStart: [Sample: SilenceEvent] = [:]
        var position = 0
        while position < samples.count {
            let end = min(position + chunk, samples.count)
            for event in detector.process(Array(samples[position..<end]), start: start + position) {
                byStart[event.start] = event
            }
            position = end
        }
        return byStart.values.sorted { $0.start < $1.start }
    }

    private func startingIn(_ events: [SilenceEvent], fromMs: Int, toMs: Int) -> [SilenceEvent] {
        events.filter { $0.start >= ms(fromMs) && $0.start <= ms(toMs) }
    }

    /// Exactly one event, starting at the first quiet frame (`fromMs`) and ending about `toMs`.
    private func assertOneEvent(_ events: [SilenceEvent], fromMs: Int, toMs: Int, file: StaticString = #filePath, line: UInt = #line) {
        let found = startingIn(events, fromMs: fromMs - 100, toMs: toMs)
        XCTAssertEqual(found.count, 1, "events \(events) for \(fromMs)...\(toMs) ms", file: file, line: line)
        guard let event = found.first else { return }
        XCTAssertEqual(Double(event.start), Double(ms(fromMs)), accuracy: 320, "start backdated to the first quiet frame", file: file, line: line)
        guard let end = event.end else { return XCTFail("still open: \(event)", file: file, line: line) }
        XCTAssertEqual(Double(end), Double(ms(toMs)), accuracy: 480, "end", file: file, line: line)
    }

    // MARK: Gap lengths

    func test50msGapIsNotASilence300msGapIs() {
        let events = run(signal(leadIn + [(50, quiet), (500, speech), (300, quiet), (500, speech)]))
        XCTAssertEqual(startingIn(events, fromMs: leadInEnd - 100, toMs: leadInEnd + 300), [], "50 ms qalqalah-sized gap")
        assertOneEvent(events, fromMs: leadInEnd + 550, toMs: leadInEnd + 850)
    }

    func test80msGapIsNotASilence() {
        let events = run(signal(leadIn + [(80, quiet), (500, speech), (300, quiet), (500, speech)]))
        XCTAssertEqual(startingIn(events, fromMs: leadInEnd - 100, toMs: leadInEnd + 300), [])
        assertOneEvent(events, fromMs: leadInEnd + 580, toMs: leadInEnd + 880)
    }

    /// A 100 ms gap holds 95 ms of whole frames (25 ms frames, 10 ms hop), so whether it reaches the "~100 ms" minimum
    /// depends on how duration is measured, which the spec leaves open. If it's found, its times must be right.
    func test100msGapIfFoundHasTheRightTimes() {
        let events = run(signal(leadIn + [(100, quiet), (500, speech), (300, quiet), (500, speech)]))
        let found = startingIn(events, fromMs: leadInEnd - 100, toMs: leadInEnd + 300)
        XCTAssertLessThanOrEqual(found.count, 1, "\(found)")
        if let event = found.first {
            XCTAssertEqual(Double(event.start), Double(ms(leadInEnd)), accuracy: 320)
            XCTAssertEqual(Double(event.end ?? -1_000_000), Double(ms(leadInEnd + 100)), accuracy: 480)
        }
        assertOneEvent(events, fromMs: leadInEnd + 600, toMs: leadInEnd + 900)
    }

    /// Clear of the boundary: over 100 ms however it is measured.
    func test120msGapIsASilence() {
        let events = run(signal(leadIn + [(120, quiet), (500, speech)]))
        assertOneEvent(events, fromMs: leadInEnd, toMs: leadInEnd + 120)
    }

    func test300msGapIsOneSilence() {
        let events = run(signal(leadIn + [(300, quiet), (500, speech)]))
        assertOneEvent(events, fromMs: leadInEnd, toMs: leadInEnd + 300)
    }

    func testQuietLeadInIsASilenceEndingAtSpeech() {
        let events = run(signal(leadIn))
        XCTAssertEqual(events.count, 1, "\(events)")
        XCTAssertEqual(Double(events.first?.start ?? -1_000_000), 0, accuracy: 320)
        XCTAssertEqual(Double(events.first?.end ?? -1_000_000), Double(ms(1000)), accuracy: 480)
    }

    // MARK: Lifecycle

    func testEmittedOnceLongEnoughOpenThenClosedUnderTheSameStart() {
        var detector = SilenceDetector()
        let gapStart = ms(leadInEnd)
        _ = detector.process(signal(leadIn), start: 0)

        let tooShort = detector.process(signal([(80, quiet)]), start: gapStart)
        XCTAssertEqual(tooShort.filter { $0.start >= gapStart - ms(100) }, [], "before 100 ms nothing is emitted")

        let opened = detector.process(signal([(50, quiet)]), start: gapStart + ms(80))
        XCTAssertEqual(opened.count, 1, "\(opened)")
        XCTAssertNil(opened.first?.end, "still silent")
        XCTAssertEqual(Double(opened.first?.start ?? -1_000_000), Double(gapStart), accuracy: 320, "start backdated")

        let closed = detector.process(signal([(170, quiet), (200, speech)]), start: gapStart + ms(130))
        XCTAssertEqual(closed.last?.start, opened.first?.start, "update upserts by start")
        XCTAssertEqual(Double(closed.last?.end ?? -1_000_000), Double(gapStart + ms(300)), accuracy: 480)
    }

    func testLongSilenceIsOneEvent() {
        let events = run(signal(leadIn + [(3000, quiet), (300, speech)]))
        assertOneEvent(events, fromMs: leadInEnd, toMs: leadInEnd + 3000)
    }

    // MARK: Time

    func testAbsoluteTimes() {
        let samples = signal(leadIn + [(300, quiet), (500, speech)])
        let base = run(samples)
        let offset = 1_000_000
        XCTAssertFalse(base.isEmpty)
        XCTAssertEqual(run(samples, start: offset), base.map { SilenceEvent(start: $0.start + offset, end: $0.end.map { $0 + offset }) })
    }

    /// Frames straddle chunks: the same audio cut differently gives the same events.
    func testChunkSizeDoesNotMatter() {
        let samples = signal(leadIn + [(50, quiet), (500, speech), (300, quiet), (500, speech)])
        let base = run(samples, chunk: 400)
        XCTAssertFalse(base.isEmpty)
        for chunk in [160, 1000, 1601, samples.count] {
            XCTAssertEqual(run(samples, chunk: chunk), base, "chunk \(chunk)")
        }
    }

    // MARK: Hysteresis: floor −60, enter below −54, exit above −51

    func testLevelBetweenThresholdsDoesNotEndASilence() {
        let events = run(signal(leadIn + [(300, quiet), (400, -52.5), (500, speech)]))
        assertOneEvent(events, fromMs: leadInEnd, toMs: leadInEnd + 700)
    }

    func testLevelBetweenThresholdsDoesNotStartASilence() {
        let events = run(signal(leadIn + [(400, -52.5), (500, speech), (300, quiet), (300, speech)]))
        XCTAssertEqual(startingIn(events, fromMs: leadInEnd - 100, toMs: leadInEnd + 600), [])
        assertOneEvent(events, fromMs: leadInEnd + 900, toMs: leadInEnd + 1200)
    }

    func testFlickerAcrossEnterThresholdIsOneEvent() {
        let events = run(signal(leadIn + flicker(600, -55, -53) + [(500, speech)]))
        assertOneEvent(events, fromMs: leadInEnd, toMs: leadInEnd + 600)
    }

    func testFlickerAcrossExitThresholdClosesOnceAndDoesNotReopen() {
        let events = run(signal(leadIn + [(300, quiet)] + flicker(600, -50, -53) + [(500, speech)]))
        assertOneEvent(events, fromMs: leadInEnd, toMs: leadInEnd + 300)
    }

    // MARK: Floor

    /// After the step −35 dB is sound while the floor remembers −60 (over 10% of the last 5 s). Once that has aged out,
    /// −35 dB is the new floor and a gap at it is a silence.
    func testFloorFollowsAStepInBackgroundNoise() {
        let events = run(signal([(1000, -60), (300, speech), (5000, -35), (700, speech), (300, -35), (500, speech)]))
        XCTAssertEqual(startingIn(events, fromMs: 1200, toMs: 5000), [], "floor must not jump early")
        assertOneEvent(events, fromMs: 7000, toMs: 7300)
    }

    /// Floor clamps at −75: entering at −69 and exiting at −66. Unclamped, digital silence puts the floor at −inf and
    /// the −74 dB tone ends the silence.
    func testDigitalSilenceClampsTheFloor() {
        let events = run(signal([(1000, -300), (500, -74), (500, speech)]))
        XCTAssertEqual(events.count, 1, "\(events)")
        XCTAssertEqual(Double(events.first?.start ?? -1_000_000), 0, accuracy: 320)
        XCTAssertEqual(Double(events.first?.end ?? -1_000_000), Double(ms(1500)), accuracy: 480)
    }
}
