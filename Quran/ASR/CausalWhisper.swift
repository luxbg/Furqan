import Accelerate
import CWhisper
import Foundation

/// The Quran Whisper turbo retrained to stream (~/Work/careless-whisper-quran, epoch 2, ggml q5_1): its encoder
/// is block-causal, so each 300 ms chunk only encodes its own frames. Needs the patched whisper.cpp
/// (careless-whisper-quran/cpp/whisper.cpp-streaming.patch, built with scripts/build_whisper.sh): encoder and
/// cross-attention caches (`whisper_encode_stream`) and per-position logits (`whisper_decode_logits_from`).
/// One whisper state, so one stream decodes at a time. A second instance made with `sharing:` has its own state on
/// the same context, so the weights are in memory once.
nonisolated final class CausalWhisperModel {
    let context: OpaquePointer
    let state: OpaquePointer
    private let owner: CausalWhisperModel?  // whose context this shares; kept alive while this state is
    let melFilters: [Float]  // nMels x 201
    let nVocab: Int
    let nMels: Int
    let eot: Int32
    let prefix: [Int32]
    let lock = NSLock()
    /// nil = ggml encodes (the Mac; a phone where Core ML is off or failed).
    private(set) var coreML: CoreMLEncoder?
    func dropCoreML() { coreML = nil }
    private let warmLock = NSLock()
    private var warmWork: DispatchWorkItem?
    private var closed = false  // guarded by `lock`

    /// iOS device builds carry it in the mapped layout (scripts/pack_whisper_mmap.py): same numbers, weights not charged to
    /// the app. QURAN_MODEL=<file> overrides it, for tests of that layout on the Mac.
    static var bundledURL: URL? {
        if let path = ProcessInfo.processInfo.environment["QURAN_MODEL"] { return URL(fileURLWithPath: path) }
        return Bundle.main.url(forResource: "ggml-quran-ep3-q5_1", withExtension: "bin")
    }
    /// The model file's size in bytes (Settings > Audio and model); nil when it is missing.
    static var bundledSize: Int? { (try? bundledURL?.resolvingSymlinksInPath().resourceValues(forKeys: [.fileSizeKey]))?.fileSize }

    /// nil when the model is not in the bundle or will not load: the app stays up and a session simply cannot start (the error state is #51).
    init?(sharing owner: CausalWhisperModel? = nil) {
        if let owner {
            guard let st = whisper_init_state_stream(owner.context) else { print("failed to create whisper state"); return nil }
            (context, state, self.owner) = (owner.context, st, owner)
            (melFilters, nVocab, nMels, eot, prefix) = (owner.melFilters, owner.nVocab, owner.nMels, owner.eot, owner.prefix)
            coreML = CoreMLEncoder()
            if coreML != nil { whisper_stream_set_lean(state) }  // ggml only opens each window then: no full cache
            _ = Tier0ASR(model: self, shadowModel: self).push([Float](repeating: 0, count: 16_000))  // see below
            return
        }
        guard let modelPath = Self.bundledURL?.path,
              let melURL = Bundle.main.url(forResource: "mel_filters_128", withExtension: "f32"),
              let melData = try? Data(contentsOf: melURL)
        else { print("streaming ASR model missing from bundle"); return nil }
        var cparams = whisper_context_default_params()
        #if targetEnvironment(simulator)
        cparams.use_gpu = false  // the simulator's Metal driver traps on the 600 MB weight upload
        #else
        cparams.use_gpu = true
        #endif
        cparams.flash_attn = false  // the decoder's flash cross-attention reads padded rows past the audio
        guard let ctx = whisper_init_from_file_with_params_no_state(modelPath, cparams) else {
            print("failed to load whisper model at \(modelPath)"); return nil
        }
        guard let st = whisper_init_state_stream(ctx) else { whisper_free(ctx); print("failed to create whisper state"); return nil }
        context = ctx
        state = st
        self.owner = nil
        melFilters = melData.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        nVocab = Int(whisper_n_vocab(ctx))
        nMels = Int(whisper_model_n_mels(ctx))
        eot = whisper_token_eot(ctx)
        prefix = [whisper_token_sot(ctx), whisper_token_lang(ctx, whisper_lang_id("ar")),
                  whisper_token_transcribe(ctx), whisper_token_not(ctx)]
        coreML = CoreMLEncoder()
        if coreML != nil { whisper_stream_set_lean(state) }
        // Metal pipelines compile on first use: pay it at load, not on the first live chunk.
        _ = Tier0ASR(model: self, shadowModel: self).push([Float](repeating: 0, count: 16_000))  // no shadow before 15 s
    }

    /// The GPU drops its clocks between 300 ms chunks and a cold encoder call costs ~10 ms more: a short matmul burst
    /// 120 ms after each chunk keeps them up for the next one.
    func keepWarm() {
        if let owner { return owner.keepWarm() }  // one warm-up graph per process, on the owner's state
        let item = DispatchWorkItem { [self] in
            lock.lock()
            defer { lock.unlock() }
            guard !closed else { return }
            _ = whisper_gpu_warm_with_state(state, 4)
        }
        warmLock.lock()
        warmWork?.cancel()
        warmWork = item
        warmLock.unlock()
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 0.12, execute: item)
    }

    /// Frees the whisper state, and the context unless it is shared (its Metal buffers) now, once. Waits for an in-flight
    /// decode via `lock`. Needed before `exit()`: ggml's static Metal teardown aborts if a context is still alive. Close
    /// the `sharing:` instances first.
    func close() {
        warmLock.lock()
        warmWork?.cancel()
        warmWork = nil
        warmLock.unlock()
        lock.lock()
        defer { lock.unlock() }
        guard !closed else { return }
        closed = true
        coreML = nil  // its caches (~245 MB) go now, even if a finished session still holds this model
        whisper_free_state(state)
        if owner == nil { whisper_free(context) }
    }

    deinit { close() }
}

/// Incremental log-mel matching the model's training-time streaming front end (whisper_rt SpectrogramStream):
/// the first frame is reflect-padded, later ones carry the previous frame's last 240 samples, the -8 dB clamp uses
/// the running maximum.
nonisolated struct StreamingMel {
    static let nFFT = 400, hop = 160, nBins = 201, firstPad = 201, carry = 240
    private static let dft: (cos: [Float], sin: [Float]) = {
        var c = [Float](repeating: 0, count: nBins * nFFT), s = c
        for k in 0..<nBins {
            for n in 0..<nFFT {
                let w = 0.5 - 0.5 * cos(2 * Double.pi * Double(n) / Double(nFFT))  // periodic Hann
                let a = 2 * Double.pi * Double(k * n) / Double(nFFT)
                c[k * nFFT + n] = Float(w * cos(a))
                s[k * nFFT + n] = Float(w * sin(a))
            }
        }
        return (c, s)
    }()

    let nMels: Int
    let filters: [Float]
    private var previous: [Float] = []
    private var isFirst = true
    private var logMax: Float = -.infinity

    init(nMels: Int, filters: [Float]) {
        self.nMels = nMels
        self.filters = filters
    }

    /// New mel frames for `frame`, row-major nMels x count.
    mutating func push(_ frame: [Float]) -> (data: [Float], count: Int) {
        var x: [Float]
        if isFirst {
            let p = min(Self.firstPad, frame.count - 1)
            x = p > 0 ? (1...p).reversed().map { frame[$0] } + frame : frame
            isFirst = false
        } else {
            x = Array(previous.suffix(Self.carry)) + frame
        }
        previous = frame
        guard x.count >= Self.nFFT else { return ([], 0) }
        let n = (x.count - Self.nFFT) / Self.hop + 1
        var frames = [Float](repeating: 0, count: n * Self.nFFT)
        for f in 0..<n {
            frames.replaceSubrange(f * Self.nFFT..<(f + 1) * Self.nFFT, with: x[f * Self.hop..<f * Self.hop + Self.nFFT])
        }
        var re = [Float](repeating: 0, count: n * Self.nBins), im = re
        cblas_sgemm(CblasRowMajor, CblasNoTrans, CblasTrans, Int32(n), Int32(Self.nBins), Int32(Self.nFFT), 1,
                    frames, Int32(Self.nFFT), Self.dft.cos, Int32(Self.nFFT), 0, &re, Int32(Self.nBins))
        cblas_sgemm(CblasRowMajor, CblasNoTrans, CblasTrans, Int32(n), Int32(Self.nBins), Int32(Self.nFFT), 1,
                    frames, Int32(Self.nFFT), Self.dft.sin, Int32(Self.nFFT), 0, &im, Int32(Self.nBins))
        var power = [Float](repeating: 0, count: n * Self.nBins)
        vDSP_vmma(re, 1, re, 1, im, 1, im, 1, &power, 1, vDSP_Length(power.count))
        var mel = [Float](repeating: 0, count: n * nMels)  // n x nMels
        cblas_sgemm(CblasRowMajor, CblasNoTrans, CblasTrans, Int32(n), Int32(nMels), Int32(Self.nBins), 1,
                    power, Int32(Self.nBins), filters, Int32(Self.nBins), 0, &mel, Int32(nMels))
        for i in mel.indices { mel[i] = log10(max(mel[i], 1e-10)) }
        logMax = max(logMax, mel.max() ?? logMax)
        let floor = logMax - 8
        var out = [Float](repeating: 0, count: n * nMels)
        for f in 0..<n {
            for m in 0..<nMels { out[m * n + f] = (max(mel[f * nMels + m], floor) + 4) / 4 }
        }
        return (out, n)
    }
}
