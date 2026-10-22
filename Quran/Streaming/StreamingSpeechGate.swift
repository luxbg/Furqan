import Accelerate
import Foundation

/// Speech gate in front of the model (port of engine.py `has_recent_speech`): energy above the window's noise
/// floor in the last ~1 s *and* at least `voicing` voiced (periodic) loud frames, so noise, clicks and
/// noise->silence transitions never reach Whisper (they make it hallucinate).
nonisolated enum StreamingSpeechGate {
    private static let frame = 1_600

    /// Per-100 ms RMS (newest first) of the last 8 s and the speech threshold.
    private static func energies(_ samples: [Float], floor: Float, mult: Float) -> (rms: [Float], threshold: Float, window: ArraySlice<Float>)? {
        let w = samples.suffix(16_000 * 8)
        guard w.count >= frame else { return nil }
        let n = w.count / frame
        let base = w.endIndex - n * frame
        var rms: [Float] = []
        for k in stride(from: n - 1, through: 0, by: -1) {
            let s = base + k * frame
            var mean: Float = 0
            w.withUnsafeBufferPointer { vDSP_rmsqv($0.baseAddress! + (s - w.startIndex), 1, &mean, vDSP_Length(frame)) }
            rms.append(mean)
        }
        return (rms, max(floor, (rms.min() ?? 0) * mult), w)
    }

    /// Periodicity (50-400 Hz normalised autocorrelation peak): recitation is mostly voiced vowels.
    private static func isVoiced(_ frameSamples: [Float], minPeak: Float = 0.5) -> Bool {
        var x = frameSamples
        var mean: Float = 0
        vDSP_meanv(x, 1, &mean, vDSP_Length(x.count))
        var neg = -mean
        vDSP_vsadd(x, 1, &neg, &x, 1, vDSP_Length(x.count))
        var e: Float = 0
        vDSP_dotpr(x, 1, x, 1, &e, vDSP_Length(x.count))
        guard e > 1e-9 else { return false }
        var peak: Float = -.infinity
        for lag in 40...320 {
            var d: Float = 0
            x.withUnsafeBufferPointer { b in
                vDSP_dotpr(b.baseAddress!, 1, b.baseAddress! + lag, 1, &d, vDSP_Length(x.count - lag))
            }
            peak = max(peak, d)
        }
        return peak / e > minPeak
    }

    static func hasRecentSpeech(_ samples: [Float], floor: Float = 0.012, mult: Float = 3, voicing: Int = 2) -> Bool {
        guard let (rms, thr, w) = energies(samples, floor: floor, mult: mult) else { return false }
        let loud = (0..<min(10, rms.count)).filter { rms[$0] > thr }
        guard !loud.isEmpty else { return false }
        if voicing == 0 { return true }
        let n = w.count / frame
        let base = w.endIndex - n * frame
        var voiced = 0
        for i in loud {
            let s = base + (n - 1 - i) * frame
            if isVoiced(Array(w[s..<(s + frame)])) { voiced += 1 }
        }
        return voiced >= voicing
    }

    static func hasTrailingSilence(_ samples: [Float], floor: Float = 0.012, mult: Float = 3) -> Bool {
        guard let (rms, thr, _) = energies(samples, floor: floor, mult: mult), rms.count >= 4 else { return false }
        return !rms.prefix(4).contains { $0 > thr }
    }
}
