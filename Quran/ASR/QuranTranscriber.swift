import Foundation
import CWhisper

/// Wraps whisper.cpp with our fine-tuned Quran Whisper large-v3 model
/// (ggml q4_0, Metal). Emits fully-diacritized Arabic text.
///
/// One set of weights, `streams` independent decode states (KV cache +
/// compute buffers only). Measured on M3 Pro: 2 streams make each decode
/// ~65% slower (615ms vs 371ms) for only +22% throughput, so latency gets
/// worse - the app uses 1. Each stream has its own lock, so a decode left
/// in flight by a just-stopped session never overlaps the next one's.
nonisolated final class QuranTranscriber {
    private let context: OpaquePointer
    private let states: [OpaquePointer]
    private let locks: [NSLock]

    var streamCount: Int { states.count }

    init(streams: Int = 1) {
        guard let modelPath = Bundle.main.path(forResource: "ggml-model-q4_0", ofType: "bin") else {
            fatalError("ASR model missing from bundle")
        }
        var cparams = whisper_context_default_params()
        cparams.use_gpu = true
        cparams.flash_attn = true
        guard let ctx = whisper_init_from_file_with_params_no_state(modelPath, cparams) else {
            fatalError("failed to load whisper model at \(modelPath)")
        }
        context = ctx
        var built: [OpaquePointer] = []
        for _ in 0..<max(1, streams) {
            guard let state = whisper_init_state(ctx) else { fatalError("failed to create whisper state") }
            built.append(state)
        }
        states = built
        locks = built.map { _ in NSLock() }
        // Pay Metal pipeline-compile / first-run cost at load, not on the
        // first live tick.
        for stream in 0..<built.count {
            _ = transcribe(samples: [Float](repeating: 0, count: 16_000), stream: stream)
        }
    }

    deinit {
        for state in states { whisper_free_state(state) }
        whisper_free(context)
    }

    struct Transcription {
        let text: String
        /// Per-text-token probability (special tokens excluded) - not used
        /// to gate anything yet; logged so a logprob gate for tashkeel
        /// halts can be tuned from real recitations.
        let tokenProbabilities: [Float]
        /// Raw UTF-8 bytes + probability per text token (a letter may span two tokens), for word-level streaming.
        var tokens: [StreamingToken] = []
        var minTokenProbability: Float? { tokenProbabilities.min() }
    }

    /// Blocking full re-decode of the given samples (16 kHz mono). Call off the main thread.
    func transcribe(samples: [Float], stream: Int = 0) -> String {
        transcribeDetailed(samples: samples, stream: stream).text
    }

    /// `audioContextMargin`: encoder frames kept beyond the audio's own
    /// length (50 frames/s); the context is rounded up to a multiple of
    /// `audioContextRounding`.
    func transcribeDetailed(
        samples: [Float], stream: Int = 0, audioContextMargin: Int = 64, audioContextRounding: Int = 64
    ) -> Transcription {
        let index = stream % states.count
        locks[index].lock()
        defer { locks[index].unlock() }
        let state = states[index]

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
        let frames = Int((Double(samples.count) / 16_000 * 50).rounded(.up)) + audioContextMargin
        let r = audioContextRounding
        params.audio_ctx = Int32(min(1500, max(256, (frames + r - 1) / r * r)))
        params.temperature = 0
        params.temperature_inc = 0
        params.translate = false

        let status: Int32 = "ar".withCString { lang in
            params.language = lang
            return samples.withUnsafeBufferPointer { buf in
                whisper_full_with_state(context, state, params, buf.baseAddress, Int32(buf.count))
            }
        }
        guard status == 0 else { return Transcription(text: "", tokenProbabilities: []) }

        var text = ""
        var probabilities: [Float] = []
        var tokens: [StreamingToken] = []
        let eot = whisper_token_eot(context)
        for i in 0..<whisper_full_n_segments_from_state(state) {
            if let c = whisper_full_get_segment_text_from_state(state, i) {
                text += String(cString: c)
            }
            for t in 0..<whisper_full_n_tokens_from_state(state, i) {
                let id = whisper_full_get_token_id_from_state(state, i, t)
                guard id < eot else { continue }
                let p = whisper_full_get_token_p_from_state(state, i, t)
                probabilities.append(p)
                if let c = whisper_token_to_str(context, id) { tokens.append(StreamingToken(bytes: Array(UnsafeBufferPointer(start: UnsafeRawPointer(c).assumingMemoryBound(to: UInt8.self), count: strlen(c))), p: p)) }
            }
        }
        return Transcription(text: text.trimmingCharacters(in: .whitespacesAndNewlines), tokenProbabilities: probabilities, tokens: tokens)
    }
}

extension QuranTranscriber: StreamingDecoder {
    func decode(_ samples: [Float]) -> StreamingDecode {
        let start = Date()
        let t = transcribeDetailed(samples: samples)
        return StreamingDecode(text: t.text, minP: t.minTokenProbability ?? 1, ms: Int(Date().timeIntervalSince(start) * 1000), tokens: t.tokens)
    }
}
