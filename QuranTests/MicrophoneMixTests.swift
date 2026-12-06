#if os(macOS)
import AVFoundation
import XCTest
@testable import Quran

final class MicrophoneMixTests: XCTestCase {
    private func buffer(channels: Int, frames: Int = 100, fill: (Int, Int) -> Float) -> AVAudioPCMBuffer {
        // >2 channels need an explicit layout (discrete, like a virtual device).
        let layout = AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | UInt32(channels))!
        let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channelLayout: layout)
        let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames))!
        buf.frameLength = AVAudioFrameCount(frames)
        for ch in 0..<channels { for i in 0..<frames { buf.floatChannelData![ch][i] = fill(ch, i) } }
        return buf
    }

    /// BlackHole 16ch with signal on channels 0-1 only must come through at
    /// full level, not averaged down by 16.
    func testSixteenChannelsWithSignalOnTwoKeepLevel() {
        let mono = MicrophoneCapture.mixToMono(buffer(channels: 16) { ch, _ in ch < 2 ? 0.5 : 0 })!
        XCTAssertEqual(mono.count, 100)
        XCTAssertEqual(mono[0], 0.5, accuracy: 1e-6)
    }

    func testSilentBufferStaysSilent() {
        let mono = MicrophoneCapture.mixToMono(buffer(channels: 16) { _, _ in 0 })!
        XCTAssertTrue(mono.allSatisfy { $0 == 0 })
    }

    func testSingleChannelPassesThrough() {
        let mono = MicrophoneCapture.mixToMono(buffer(channels: 1) { _, i in Float(i) / 100 })!
        XCTAssertEqual(mono[50], 0.5, accuracy: 1e-6)
    }
}
#endif
