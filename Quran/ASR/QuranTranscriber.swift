import Foundation
import CWhisper

/// Wraps whisper.cpp with our fine-tuned Quran Whisper large-v3 model
/// (ggml q4_0, Metal). Emits fully-diacritized Arabic text.
nonisolated final class QuranTranscriber {
    private let context: OpaquePointer

    init() {
        guard let modelPath = Bundle.main.path(forResource: "ggml-model-q4_0", ofType: "bin") else {
            fatalError("ASR model missing from bundle")
        }
        var cparams = whisper_context_default_params()
        cparams.use_gpu = true
        cparams.flash_attn = true
        guard let ctx = whisper_init_from_file_with_params(modelPath, cparams) else {
            fatalError("failed to load whisper model at \(modelPath)")
        }
        context = ctx
        // Pay Metal pipeline-compile / first-run cost at load, not on the
        // first live tick.
        _ = transcribe(samples: [Float](repeating: 0, count: 16_000))
    }

    deinit {
        whisper_free(context)
    }

    struct Transcription {
        let text: String
        /// Per-text-token probability (special tokens excluded) - not used
        /// to gate anything yet; logged so a logprob gate for tashkeel
        /// halts can be tuned from real recitations.
        let tokenProbabilities: [Float]
        var minTokenProbability: Float? { tokenProbabilities.min() }
    }

    /// Blocking full re-decode of the given samples (16 kHz mono). Call off the main thread.
    func transcribe(samples: [Float]) -> String {
        transcribeDetailed(samples: samples).text
    }

    func transcribeDetailed(samples: [Float]) -> Transcription {
        var params = whisper_full_default_params(WHISPER_SAMPLING_GREEDY)
        params.print_progress = false
        params.print_realtime = false
        params.print_special = false
        params.print_timestamps = false
        params.no_timestamps = true
        params.single_segment = true
        params.no_context = true
        params.n_threads = 4
        params.suppress_blank = true
        params.no_speech_thold = 0.5
        // Whisper's encoder always runs on a 30s padded window (1500
        // frames, 50/s). Shrinking it to just cover the audio cuts encode
        // time ~3x for a 10s window (715ms -> 248ms measured, q4_0 Metal).
        let frames = Int((Double(samples.count) / 16_000 * 50).rounded(.up)) + 64
        params.audio_ctx = Int32(min(1500, max(256, (frames + 63) / 64 * 64)))
        params.temperature = 0
        params.temperature_inc = 0
        params.translate = false

        let status: Int32 = "ar".withCString { lang in
            params.language = lang
            return samples.withUnsafeBufferPointer { buf in
                whisper_full(context, params, buf.baseAddress, Int32(buf.count))
            }
        }
        guard status == 0 else { return Transcription(text: "", tokenProbabilities: []) }

        var text = ""
        var probabilities: [Float] = []
        let eot = whisper_token_eot(context)
        for i in 0..<whisper_full_n_segments(context) {
            if let c = whisper_full_get_segment_text(context, i) {
                text += String(cString: c)
            }
            for t in 0..<whisper_full_n_tokens(context, i) where whisper_full_get_token_id(context, i, t) < eot {
                probabilities.append(whisper_full_get_token_p(context, i, t))
            }
        }
        return Transcription(text: text.trimmingCharacters(in: .whitespacesAndNewlines), tokenProbabilities: probabilities)
    }
}
