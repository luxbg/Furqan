import Accelerate
import CWhisper
import Foundation

/// The Quran Whisper turbo retrained to stream (~/Work/careless-whisper-quran, step 24,900, ggml q5_1): its encoder
/// is block-causal, so each 300 ms chunk only encodes its own frames. Needs the patched whisper.cpp
/// (careless-whisper-quran/cpp/whisper.cpp-streaming.patch, built with scripts/build_whisper.sh): encoder and
/// cross-attention caches (`whisper_encode_stream`) and per-position logits (`whisper_decode_logits_from`).
/// One whisper state, so one stream decodes at a time.
nonisolated final class CausalWhisperModel {
    let context: OpaquePointer
    let melFilters: [Float]  // nMels x 201
    let nVocab: Int
    let nMels: Int
    let eot: Int32
    let prefix: [Int32]
    let lock = NSLock()

    init() {
        guard let modelPath = Bundle.main.path(forResource: "ggml-quran-stream-q5_1", ofType: "bin"),
              let melURL = Bundle.main.url(forResource: "mel_filters_128", withExtension: "f32"),
              let melData = try? Data(contentsOf: melURL)
        else { fatalError("streaming ASR model missing from bundle") }
        var cparams = whisper_context_default_params()
        cparams.use_gpu = true
        cparams.flash_attn = false  // the decoder's flash cross-attention reads padded rows past the audio
        guard let ctx = whisper_init_from_file_with_params(modelPath, cparams) else {
            fatalError("failed to load whisper model at \(modelPath)")
        }
        context = ctx
        melFilters = melData.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        nVocab = Int(whisper_n_vocab(ctx))
        nMels = Int(whisper_model_n_mels(ctx))
        eot = whisper_token_eot(ctx)
        prefix = [whisper_token_sot(ctx), whisper_token_lang(ctx, whisper_lang_id("ar")),
                  whisper_token_transcribe(ctx), whisper_token_not(ctx)]
        // Metal pipelines compile on first use: pay it at load, not on the first live chunk.
        let warmup = CausalWhisperStream(model: self)
        _ = warmup.push([Float](repeating: 0, count: 16_000))
    }

    deinit { whisper_free(context) }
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

/// One streaming segment (at most ~30 s, Whisper's window) from a fresh state: the decode rules the model was
/// evaluated with (careless-whisper-quran quran/stream_cpp.py). Per chunk: one batched decoder pass re-checks the
/// last `lookBack` tokens against the previous chunk's logits and rolls back at the first token that got less likely
/// without being the top choice; then up to `maxTokens` greedy tokens on whisper.cpp's KV cache.
nonisolated final class CausalWhisperStream {
    static let lookahead = 40 + 320               // mel padding + 20 ms on the first chunk, as in training
    static let maxSamples = 30 * 16_000 - 2 * 160 // stay inside the 3000-frame window

    let model: CausalWhisperModel
    let chunkMs: Int
    let lookBack: Int
    let maxTokens: Int
    let extraBlocks = 1
    let threads: Int32 = 4
    private let chunk: Int
    private var mel: StreamingMel
    private var melRows: [[Float]]
    private(set) var tokens: [Int32]
    private var lastLogits: [Int: [Float]] = [:]
    private(set) var chunks = 0
    private var framesDone = 0
    private(set) var samples: [Float] = []
    private(set) var lastChunkMs = 0

    init(model: CausalWhisperModel, chunkMs: Int = 300, lookBack: Int = 8, maxTokens: Int = 8) {
        self.model = model
        self.chunkMs = chunkMs
        self.lookBack = lookBack
        self.maxTokens = maxTokens
        chunk = chunkMs * 16
        mel = StreamingMel(nMels: model.nMels, filters: model.melFilters)
        melRows = Array(repeating: [], count: model.nMels)
        tokens = model.prefix
    }

    var isFull: Bool { (chunks + 2) * chunk + Self.lookahead > Self.maxSamples }

    /// Appends audio and decodes every chunk it completes. Returns how many chunks were decoded.
    @discardableResult
    func push(_ new: [Float]) -> Int {
        samples += new
        var decoded = 0
        while samples.count >= (chunks + 1) * chunk + Self.lookahead, !isFull {
            let lo = chunks == 0 ? 0 : chunks * chunk + Self.lookahead
            step(Array(samples[lo..<(chunks + 1) * chunk + Self.lookahead]))
            decoded += 1
        }
        return decoded
    }

    var text: String {
        var bytes: [UInt8] = []
        for t in tokens.dropFirst(model.prefix.count) {
            guard let c = whisper_token_to_str(model.context, t) else { continue }
            bytes += UnsafeBufferPointer(start: UnsafeRawPointer(c).assumingMemoryBound(to: UInt8.self), count: strlen(c))
        }
        // a letter can be split over two byte tokens: drop a half-decoded one at the end
        return String(decoding: bytes, as: UTF8.self).replacingOccurrences(of: "\u{FFFD}", with: "")
            .trimmingCharacters(in: .whitespaces)
    }

    private func argmax(_ row: [Float]) -> Int {
        var value: Float = 0
        var index: vDSP_Length = 0
        vDSP_maxvi(row, 1, &value, &index, vDSP_Length(row.count))
        return Int(index)
    }

    /// Logits rows for positions `first..<toks.count`, cut at <|endoftext|> (specials and timestamps suppressed).
    private func logits(_ toks: [Int32], nPast: Int, first: Int) -> [[Float]]? {
        let ctx = model.context
        let rc = toks.withUnsafeBufferPointer {
            whisper_decode_logits_from(ctx, $0.baseAddress, Int32(toks.count), Int32(nPast), threads, Int32(first))
        }
        guard rc == 0, let p = whisper_get_logits(ctx) else { return nil }
        let keep = Int(model.eot) + 1
        return (first..<toks.count).map { Array(UnsafeBufferPointer(start: p + $0 * model.nVocab, count: keep)) }
    }

    private func step(_ frame: [Float]) {
        let start = Date()
        let (data, n) = mel.push(frame)
        for m in 0..<model.nMels { melRows[m] += data[m * n..<(m + 1) * n] }
        let nLen = melRows[0].count
        let nCtx = nLen / 2
        let block = chunkMs / 20
        // recompute from the first frame whose mask reaches past what existed last time
        let f0 = framesDone < block * (extraBlocks + 1) ? 0 : block * (framesDone / block)
        // whisper_set_mel wants [nMels][nLen] contiguous; memcpy per row (a generic join is slow in Debug builds)
        var flat = [Float](repeating: 0, count: model.nMels * nLen)
        flat.withUnsafeMutableBufferPointer { dst in
            for m in 0..<model.nMels {
                melRows[m].withUnsafeBufferPointer { src in
                    (dst.baseAddress! + m * nLen).update(from: src.baseAddress!, count: nLen)
                }
            }
        }

        model.lock.lock()
        defer { model.lock.unlock() }
        let ctx = model.context
        _ = flat.withUnsafeBufferPointer { whisper_set_mel(ctx, $0.baseAddress, Int32(nLen), Int32(model.nMels)) }
        guard whisper_encode_stream(ctx, Int32(f0), Int32(nCtx), Int32(block), Int32(extraBlocks), threads) == 0 else {
            print("[causal] encode failed at frames \(f0)..<\(nCtx)")
            return
        }
        framesDone = nCtx

        let firstChunk = chunks == 0
        chunks += 1
        var toks = tokens
        var fresh: [Int: [Float]] = [:]
        let first = max(toks.count - lookBack - 2, 0)
        guard let rows = logits(toks, nPast: 0, first: first) else { return }
        for (k, row) in rows.enumerated() { fresh[first + k] = row }

        var stable = true
        let lo = max(toks.count - lookBack - 1, 3)
        if !firstChunk, lo < toks.count - 1 {
            for p in lo..<(toks.count - 1) {
                let tok = Int(toks[p + 1])
                guard let row = fresh[p], let prev = lastLogits[p], tok < row.count else { continue }
                if prev[tok] <= row[tok] || argmax(row) == tok { continue }
                toks = Array(toks[...p])
                stable = false
                break
            }
        }
        var budget = maxTokens + (stable ? 1 : 0)
        var next = fresh[toks.count - 1].map(argmax) ?? Int(model.eot)
        while next != Int(model.eot), budget > 0, toks.count < 440 {
            toks.append(Int32(next))
            budget -= 1
            if budget == 0 { break }
            guard let row = logits([Int32(next)], nPast: toks.count - 1, first: 0)?.first else { break }
            fresh[toks.count - 1] = row
            next = argmax(row)
        }
        let previous = tokens
        tokens = toks
        lastLogits = fresh
        lastChunkMs = Int(Date().timeIntervalSince(start) * 1000)
        if logLetters { logDelta(from: previous, to: toks) }
    }

    /// Per-chunk letter log: tokens rolled back (-) and added (+), one unit per letter/harakah.
    var logLetters = true

    private func logDelta(from old: [Int32], to new: [Int32]) {
        var k = 0
        while k < min(old.count, new.count), old[k] == new[k] { k += 1 }
        guard k < old.count || k < new.count else { return }
        let t = String(format: "%6.2fs %3dms", Double(chunks * chunkMs) / 1000, lastChunkMs)
        var line = "[letters] \(t)"
        if k < old.count { line += "  -[" + units(Array(old[k...])).joined(separator: "|") + "]" }
        if k < new.count { line += "  +[" + units(Array(new[k...])).joined(separator: "|") + "]" }
        print(line)
    }

    /// Token texts, merging byte tokens until they form whole UTF-8 characters (a letter can span two tokens).
    private func units(_ toks: [Int32]) -> [String] {
        var out: [String] = []
        var bytes: [UInt8] = []
        for t in toks where t < model.eot {
            guard let c = whisper_token_to_str(model.context, t) else { continue }
            bytes += UnsafeBufferPointer(start: UnsafeRawPointer(c).assumingMemoryBound(to: UInt8.self), count: strlen(c))
            if let s = String(bytes: bytes, encoding: .utf8) {
                out.append(s.replacingOccurrences(of: " ", with: "␣"))
                bytes = []
            }
        }
        if !bytes.isEmpty { out.append("…") }
        return out
    }
}

/// Live front end for `RecitationSession`: cuts the mic stream into segments at pauses (and before the 30 s window
/// fills), streams each through `CausalWhisperStream`, and reports words. The last word of an open segment can still
/// change (the decoder re-checks its last 8 tokens), so it is a preview; everything before it, and whole finished
/// segments, are committed.
nonisolated final class CausalStreamingASR {
    struct Update {
        var committed: [String]
        var preview: [String]
        /// Indices into `committed + preview` of words the reciter stopped after (a gap, or the segment's end).
        var pauseAfter: Set<Int>
        var trailingSilence: Bool
        var chunks: Int
        var ms: Int
    }

    let model: CausalWhisperModel
    var chunkMs = 300
    var pauseMs = 900
    var speechDb: Float = 12

    private var stream: CausalWhisperStream?
    private var finished: [String] = []
    private var finishedPauses: Set<Int> = []
    /// Word counts of the open segment's text when speech resumed after a gap.
    private var openPauses: Set<Int> = []
    var gapMs = 240
    private var lastTotal = 0
    private var pending: [Float] = []
    private var recent: [[Float]] = []
    private var floorDb: Float = -60
    private var quiet = 0
    private static let block = 320  // 20 ms
    private static let prerollBlocks = 15

    init(model: CausalWhisperModel) { self.model = model }

    func reset() {
        stream = nil; finished = []; finishedPauses = []; openPauses = []; lastTotal = 0; pending = []; recent = []; floorDb = -60; quiet = 0
    }

    func poll(samples: [Float], total: Int) -> Update {
        let newCount = min(max(0, total - lastTotal), samples.count)
        lastTotal = total
        pending += samples.suffix(newCount)
        var chunks = 0
        var ms = 0
        var offset = 0
        while pending.count - offset >= Self.block {
            let b = Array(pending[offset..<offset + Self.block])
            offset += Self.block
            var rms: Float = 0
            vDSP_rmsqv(b, 1, &rms, vDSP_Length(b.count))
            let db = 20 * log10(rms + 1e-9)
            floorDb = db < floorDb ? db : floorDb + 0.01  // drops at once, rises 0.5 dB/s
            let speech = db > floorDb + speechDb
            recent.append(b)
            if recent.count > Self.prerollBlocks { recent.removeFirst() }
            if stream == nil {
                guard speech else { continue }
                let s = CausalWhisperStream(model: model, chunkMs: chunkMs)
                chunks += s.push(Array(recent.dropLast().joined()))  // keep the first letter
                stream = s
                quiet = 0
                openPauses = []
            }
            guard let s = stream else { continue }
            let n = s.push(b)
            if n > 0 { chunks += n; ms = s.lastChunkMs }
            // Resuming after a gap: everything decoded so far preceded it (the gap's own chunks are decoded by now).
            if speech, quiet >= gapMs / 20 { openPauses.insert(Self.words(s.text).count) }
            quiet = speech ? 0 : quiet + 1
            if quiet >= pauseMs / 20 || s.isFull {
                let words = Self.words(s.text)
                for n in openPauses where n > 0 { finishedPauses.insert(finished.count + n - 1) }
                if !words.isEmpty, !s.isFull { finishedPauses.insert(finished.count + words.count - 1) }
                finished += words
                openPauses = []
                stream = nil
            }
        }
        pending.removeFirst(offset)
        let open = stream.map { Self.words($0.text) } ?? []
        let pauses = finishedPauses.union(openPauses.filter { $0 > 0 }.map { finished.count + $0 - 1 })
        return Update(committed: finished + open.dropLast(), preview: Array(open.suffix(1)), pauseAfter: pauses,
                      trailingSilence: stream == nil || quiet >= 20, chunks: chunks, ms: ms)
    }

    private static func words(_ text: String) -> [String] { text.split(separator: " ").map(String.init) }
}
