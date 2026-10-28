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
    /// Chunk at which each token was appended, parallel to `tokens`.
    private var tokenChunk: [Int]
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
        tokenChunk = Array(repeating: 0, count: model.prefix.count)
    }

    var isFull: Bool { (chunks + 2) * chunk + Self.lookahead > Self.maxSamples }

    /// Independent copy of the decode state (the encoder cache lives in the shared whisper context). The encoder is
    /// block-causal, so pushing more audio into the copy only rewrites frames the original recomputes on its next chunk
    /// anyway: a copy can be flushed with silence while the original keeps streaming.
    func copy() -> CausalWhisperStream {
        let c = CausalWhisperStream(model: model, chunkMs: chunkMs, lookBack: lookBack, maxTokens: maxTokens)
        c.mel = mel; c.melRows = melRows; c.tokens = tokens; c.tokenChunk = tokenChunk; c.lastLogits = lastLogits
        c.chunks = chunks; c.framesDone = framesDone; c.samples = samples; c.lastChunkMs = lastChunkMs; c.logLetters = false
        return c
    }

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

    /// Slides the window instead of restarting: drops the oldest audio, re-encodes what is kept in one pass (fresh
    /// positions, so the 30 s limit moves) and keeps the text decoded from it, which then starts at a word. Returns the
    /// samples dropped from the front, or nil when there is no word boundary to cut at.
    func rebase(keepMs: Int, marginChunks: Int = 1) -> Int? {
        rebase(target: chunks - keepMs / chunkMs, marginChunks: marginChunks)?.dropped
    }

    /// `rebase` at about chunk `target` (cut at the first word that started after it, `marginChunks` of audio before).
    /// Also returns the text of the dropped tokens (the words before the cut).
    func rebase(target: Int, marginChunks: Int) -> (dropped: Int, before: String)? {
        guard target > marginChunks else { return nil }
        let prefixCount = model.prefix.count
        func startsWord(_ t: Int32) -> Bool { whisper_token_to_str(model.context, t).map { $0.pointee == 0x20 } ?? false }
        var cut: (drop: Int, token: Int)?
        for d in stride(from: target, through: max(target - 6, marginChunks + 1), by: -1) {
            if let i = tokenChunk.indices.first(where: { $0 >= prefixCount && tokenChunk[$0] > d && tokens[$0] < model.eot }), startsWord(tokens[i]) {
                cut = (d - marginChunks, i)
                break
            }
        }
        guard let (drop, first) = cut else { return nil }
        let start = Date()
        let x = drop * chunk
        var beforeBytes: [UInt8] = []
        for t in tokens[prefixCount..<first] where t < model.eot {
            if let c = whisper_token_to_str(model.context, t) {
                beforeBytes += UnsafeBufferPointer(start: UnsafeRawPointer(c).assumingMemoryBound(to: UInt8.self), count: strlen(c))
            }
        }
        let before = String(decoding: beforeBytes, as: UTF8.self).trimmingCharacters(in: .whitespaces)
        // the first kept word loses its leading space, as the first word of a fresh stream has none
        var kept = Array(tokens[first...])
        var keptChunk = Array(tokenChunk[first...])
        if let end = kept.dropFirst().firstIndex(where: { startsWord($0) }) ?? Optional(kept.count) {
            var bytes: [UInt8] = []
            for t in kept[..<end] where t < model.eot {
                if let c = whisper_token_to_str(model.context, t) {
                    bytes += UnsafeBufferPointer(start: UnsafeRawPointer(c).assumingMemoryBound(to: UInt8.self), count: strlen(c))
                }
            }
            let word = String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespaces)
            var buf = [Int32](repeating: 0, count: 64)
            let n = Int(whisper_tokenize(model.context, word, &buf, 64))
            if n > 0 {
                kept.replaceSubrange(0..<end, with: buf[..<n])
                keptChunk.replaceSubrange(0..<end, with: Array(repeating: keptChunk[0], count: n))
            }
        }
        samples = Array(samples[x...])
        tokens = model.prefix + kept
        tokenChunk = Array(repeating: 0, count: prefixCount) + keptChunk.map { $0 - drop }
        chunks -= drop
        mel = StreamingMel(nMels: model.nMels, filters: model.melFilters)
        melRows = Array(repeating: [], count: model.nMels)
        for k in 0..<chunks {
            let lo = k == 0 ? 0 : k * chunk + Self.lookahead
            let (data, n) = mel.push(Array(samples[lo..<(k + 1) * chunk + Self.lookahead]))
            for m in 0..<model.nMels { melRows[m] += data[m * n..<(m + 1) * n] }
        }
        let melMs = Int(Date().timeIntervalSince(start) * 1000)
        let nLen = melRows[0].count
        let nCtx = nLen / 2
        var flat = [Float](repeating: 0, count: model.nMels * nLen)
        for m in 0..<model.nMels { flat.replaceSubrange(m * nLen..<(m + 1) * nLen, with: melRows[m]) }
        model.lock.lock()
        defer { model.lock.unlock() }
        let ctx = model.context
        _ = flat.withUnsafeBufferPointer { whisper_set_mel(ctx, $0.baseAddress, Int32(nLen), Int32(model.nMels)) }
        guard whisper_encode_stream(ctx, 0, Int32(nCtx), Int32(chunkMs / 20), Int32(extraBlocks), threads) == 0 else {
            print("[causal] rebase encode failed")
            return nil
        }
        framesDone = nCtx
        // the old logits came from the old encoder state: the next chunk's rollback check compares against fresh ones
        let from = max(tokens.count - lookBack - 2, 0)
        lastLogits = [:]
        if let rows = logits(tokens, nPast: 0, first: from) {
            for (k, row) in rows.enumerated() { lastLogits[from + k] = row }
        }
        print("[rebase] dropped \(Double(x) / 16000)s, kept \(chunks) chunks, mel \(melMs) ms, total \(Int(Date().timeIntervalSince(start) * 1000)) ms")
        return (x, before)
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

    /// Audio samples the decoder has consumed so far.
    var decodedSamples: Int { chunks == 0 ? 0 : chunks * chunk + Self.lookahead }

    /// Estimated end (in samples) of each word of `text`: a token's time is its slot within the chunk it appeared in.
    func wordEnds() -> [Int] {
        var perChunk: [Int: Int] = [:]
        for i in model.prefix.count..<tokens.count where tokens[i] < model.eot { perChunk[tokenChunk[i], default: 0] += 1 }
        var seen: [Int: Int] = [:]
        var ends: [Int] = []
        for i in model.prefix.count..<tokens.count where tokens[i] < model.eot {
            let c = tokenChunk[i]
            let k = seen[c, default: 0]
            seen[c] = k + 1
            let lo = c <= 1 ? 0 : (c - 1) * chunk + Self.lookahead
            let time = lo + (k + 1) * (c * chunk + Self.lookahead - lo) / perChunk[c, default: 1]
            let spaced = whisper_token_to_str(model.context, tokens[i]).map { $0.pointee == 0x20 } ?? false
            if spaced || ends.isEmpty { ends.append(time) } else { ends[ends.count - 1] = time }
        }
        return ends
    }

    /// Words of `text` the decoder can no longer change: each step only re-checks (and may roll back) tokens from
    /// `tokens.count - lookBack - 1` on, so a word whose next word already starts before that point is final.
    var stableWordCount: Int {
        let lo = tokens.count - lookBack - 1
        let first = model.prefix.count
        guard lo > first else { return 0 }
        var starts = 0
        for i in first..<lo where tokens[i] < model.eot {
            if i == first || (whisper_token_to_str(model.context, tokens[i]).map { $0.pointee == 0x20 } ?? false) { starts += 1 }
        }
        return max(0, starts - 1)
    }

    /// Chunk at which the first token of the word `back` words before the last (still open) one appeared.
    func wordStartChunk(back: Int = 0) -> Int? {
        var skip = back
        for i in stride(from: tokens.count - 1, through: model.prefix.count, by: -1) where tokens[i] < model.eot {
            if let c = whisper_token_to_str(model.context, tokens[i]), c.pointee == 0x20 {
                if skip == 0 { return tokenChunk[i] }
                skip -= 1
            }
        }
        return skip == 0 && tokenChunk.count > model.prefix.count ? tokenChunk[model.prefix.count] : nil
    }

    /// Chunk at which the last (still open) word's first token appeared.
    var lastWordStartChunk: Int { wordStartChunk() ?? 0 }

    /// The text's last word with each possible final mark (none, a harakah, sukun, a tanween), scored as how the text
    /// ends on the current audio: probabilities across those endings, and which one the model wrote. For a word the
    /// reciter stopped on (call right after the flush), so a near-random final harakah can be told from a sure one.
    func finalMarkEvidence() -> WaqfEvidence? {
        model.lock.lock()
        defer { model.lock.unlock() }
        let prefixCount = model.prefix.count
        func startsWord(_ t: Int32) -> Bool { whisper_token_to_str(model.context, t).map { $0.pointee == 0x20 } ?? false }
        guard let i0 = tokens.indices.last(where: { $0 >= prefixCount && tokens[$0] < model.eot && startsWord(tokens[$0]) }),
              let last = text.split(separator: " ").last.map(String.init)
        else { return nil }
        let head = Array(tokens[..<i0])
        var scalars = Array(last.unicodeScalars)
        // the trailing marks; the final harakah is the one that isn't a shadda (kept in place)
        var markEnd = scalars.count
        while markEnd > 0, (0x064B...0x0652).contains(scalars[markEnd - 1].value) { markEnd -= 1 }
        let slot = scalars[markEnd...].firstIndex { $0.value != 0x0651 }
        let emitted = slot.map { scalars[$0].value } ?? 0
        if let slot { scalars.remove(at: slot) }
        let at = slot ?? scalars.count
        var scores: [UInt32: Float] = [:]
        for mark in WaqfEvidence.marks {
            var alt = scalars
            if mark != 0 { alt.insert(Unicode.Scalar(mark)!, at: at) }
            let word = " " + String(String.UnicodeScalarView(alt))
            var buf = [Int32](repeating: 0, count: 64)
            let n = Int(whisper_tokenize(model.context, word, &buf, 64))
            guard n > 0 else { continue }
            let seq = head + buf.prefix(n)
            guard let rows = logits(seq, nPast: 0, first: head.count - 1), rows.count == n + 1 else { continue }
            var score: Float = 0
            for (j, row) in rows.enumerated() {
                let target = j < n ? Int(buf[j]) : Int(model.eot)
                guard target < row.count else { continue }
                score += row[target] - logSumExp(row)
            }
            scores[mark] = score
        }
        guard let top = scores.values.max() else { return nil }
        let total = scores.values.reduce(0) { $0 + exp($1 - top) }
        return WaqfEvidence(emitted: emitted, endings: scores.mapValues { exp($0 - top) / total })
    }

    private func logSumExp(_ row: [Float]) -> Float {
        var top: Float = 0
        vDSP_maxv(row, 1, &top, vDSP_Length(row.count))
        return top + log(row.reduce(0) { $0 + exp($1 - top) })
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
        var kept = Array(tokenChunk.prefix(toks.count))
        var budget = maxTokens + (stable ? 1 : 0)
        var next = fresh[toks.count - 1].map(argmax) ?? Int(model.eot)
        while next != Int(model.eot), budget > 0, toks.count < 440 {
            toks.append(Int32(next))
            kept.append(chunks)
            budget -= 1
            if budget == 0 { break }
            guard let row = logits([Int32(next)], nPast: toks.count - 1, first: 0)?.first else { break }
            fresh[toks.count - 1] = row
            next = argmax(row)
        }
        let previous = tokens
        tokens = toks
        tokenChunk = kept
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
        /// How many of `committed + preview` are final (never change again); nil = the front end can't tell.
        var settled: Int?
        /// The model's certainty about the final mark of stopped-on words, by index into `committed + preview`.
        var waqf: [Int: WaqfEvidence] = [:]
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
    /// Gaps (midpoint, end, in the open stream's samples) whose word isn't known yet: the decoder trails the audio, so
    /// the words decoded when speech resumes don't yet include the one before the gap.
    private var pendingGaps: [(mid: Int, end: Int)] = []
    var gapMs = 240
    /// Past this much streamed audio, the next short silence closes the segment, so the 30 s window rarely fills
    /// mid-word (a forced cut re-decodes the preroll and repeats the word's first letters).
    var softCutAfterMs = 20_000
    var softCutQuietMs = 600
    /// Audio kept when a full window slides (the rest is dropped and the window re-encoded).
    var rebaseKeepMs = 15_000
    private var lastTotal = 0
    private var pending: [Float] = []
    private var recent: [[Float]] = []
    private var floorDb: Float = -60
    private var quiet = 0
    /// After a window handover the new stream can re-hear the end of the previous word: its first word is dropped
    /// when it repeats the last committed one (compared without harakat).
    private var handoverDropsFirst = false
    private static let block = 320  // 20 ms
    /// Silence a handed-over stream starts with, like the quiet before a first word: it garbles a word that begins at sample 0.
    private static let handoverSilence = 300
    private static let prerollBlocks = 15

    init(model: CausalWhisperModel) { self.model = model }

    func reset() {
        stream = nil; handoverDropsFirst = false; finished = []; finishedPauses = []; openPauses = []; pendingGaps = []; lastTotal = 0; pending = []; recent = []; floorDb = -60; quiet = 0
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
                pendingGaps = []
            }
            guard let s = stream else { continue }
            let n = s.push(b)
            if n > 0 { chunks += n; ms = s.lastChunkMs }
            // Resuming after a gap: everything decoded so far preceded it (the gap's own chunks are decoded by now).
            if speech, quiet >= gapMs / 20 {
                let end = s.samples.count - Self.block
                pendingGaps.append((end - quiet * Self.block / 2, end))
            }
            resolveGaps(s, force: false)
            quiet = speech ? 0 : quiet + 1
            // The closer to a full window, the shorter a gap that may close the segment (a forced mid-speech cut garbles).
            let softCutQuiet = s.chunks * chunkMs >= softCutAfterMs + 4_000 ? gapMs / 2 : s.chunks * chunkMs >= softCutAfterMs ? softCutQuietMs : Int.max
            let softCut = softCutQuiet != Int.max && quiet >= softCutQuiet / 20
            if s.isFull, !softCut, quiet < pauseMs / 20, rebase(s) { continue }
            if s.isFull, !softCut, quiet < pauseMs / 20 {
                // Window full mid-speech: hand the open word over to a new stream that restarts at its onset, so
                // the cut doesn't split a word.
                resolveGaps(s, force: true)
                var words = streamWords(s)
                let open = words.popLast()
                for n in openPauses where n > 0 && n <= words.count { finishedPauses.insert(finished.count + n - 1) }
                finished += words
                openPauses = []
                pendingGaps = []
                stream = nil
                handoverDropsFirst = false
                guard open != nil else { continue }
                let chunk = chunkMs * 16
                // The word's first token appeared in chunk `lastWordStartChunk`, so its onset is in that chunk or just
                // before it; look back one chunk-and-a-bit, not a fixed number of chunks.
                // A fresh stream garbles the word it opens on, so it opens on the word before the open one (already committed;
                // its re-decoded copy is dropped) and the open word is decoded with context.
                let back = words.isEmpty ? 0 : 1
                let anchor = s.wordStartChunk(back: back) ?? s.lastWordStartChunk
                let hi = min(s.samples.count, anchor * chunk + CausalWhisperStream.lookahead)
                let lo = max(0, hi - chunk - 200 * 16)
                var energy: [(index: Int, rms: Float)] = []
                for i in stride(from: lo, to: hi, by: Self.block) where i + Self.block <= s.samples.count {
                    var r: Float = 0
                    vDSP_rmsqv(Array(s.samples[i..<i + Self.block]), 1, &r, vDSP_Length(Self.block))
                    energy.append((i, r))
                }
                // Start at the latest real gap (well under the window's loudest speech) so the new stream neither opens
                // mid-letter nor inside the previous word; with no gap, at the quietest block.
                let gap = 0.15 * (energy.map(\.rms).max() ?? 0)
                let start = energy.last(where: { $0.rms <= gap })?.index ?? energy.min(by: { $0.rms < $1.rms })?.index ?? lo
                let next = CausalWhisperStream(model: model, chunkMs: chunkMs)
                chunks += next.push([Float](repeating: 0, count: Self.handoverSilence * 16) + Array(s.samples[start...]))
                stream = next
                handoverDropsFirst = back == 1
                quiet = 0
                continue
            }
            if quiet >= pauseMs / 20 || s.isFull || softCut {
                // The decoder trails the audio by up to two chunks: let it finish the last word before the stream closes.
                if !s.isFull { chunks += s.push([Float](repeating: 0, count: 2 * chunkMs * 16 + CausalWhisperStream.lookahead)) }
                resolveGaps(s, force: true)
                let words = streamWords(s)
                for n in openPauses where n > 0 { finishedPauses.insert(finished.count + n - 1) }
                if !words.isEmpty, !s.isFull, !softCut { finishedPauses.insert(finished.count + words.count - 1) }
                finished += words
                openPauses = []
                pendingGaps = []
                stream = nil
            }
        }
        pending.removeFirst(offset)
        let open = stream.map { streamWords($0) } ?? []
        let pauses = finishedPauses.union(openPauses.filter { $0 > 0 }.map { finished.count + $0 - 1 })
        return Update(committed: finished + open.dropLast(), preview: Array(open.suffix(1)), pauseAfter: pauses,
                      trailingSilence: stream == nil || quiet >= 20 + chunkMs / 20, chunks: chunks, ms: ms)
    }

    /// Window full mid-speech: slide it (see `CausalWhisperStream.rebase`) and move the words that left the front to
    /// `finished`. False when it can't, and the caller hands over to a new stream.
    private func rebase(_ s: CausalWhisperStream) -> Bool {
        resolveGaps(s, force: true)
        let before = streamWords(s)
        let rawBefore = Self.words(s.text).count
        guard let dropped = s.rebase(keepMs: rebaseKeepMs) else { return false }
        let echo = handoverDropsFirst ? 1 : 0
        let droppedRaw = rawBefore - Self.words(s.text).count
        let left = max(0, droppedRaw - echo)
        for n in openPauses where n > 0 && n <= left { finishedPauses.insert(finished.count + n - 1) }
        openPauses = Set(openPauses.filter { $0 > left }.map { $0 - left })
        finished += before.prefix(left)
        handoverDropsFirst = echo == 1 && droppedRaw == 0
        pendingGaps = pendingGaps.map { ($0.mid - dropped, $0.end - dropped) }.filter { $0.end >= 0 }
        s.push([])
        return true
    }

    /// Marks each gap whose end the decoder has reached: the pause follows the last word that ended before the gap's
    /// midpoint (falling back to the words decoded so far if the timing doesn't line up with the text).
    private func resolveGaps(_ s: CausalWhisperStream, force: Bool) {
        guard !pendingGaps.isEmpty else { return }
        let ready = pendingGaps.filter { force || s.decodedSamples >= $0.end }
        guard !ready.isEmpty else { return }
        pendingGaps.removeAll { gap in ready.contains { $0.mid == gap.mid } }
        let count = streamWords(s).count
        var ends = s.wordEnds()
        if handoverDropsFirst, !ends.isEmpty { ends.removeFirst() }
        for gap in ready {
            let n = ends.count == count ? ends.filter { $0 <= gap.mid }.count : count
            if n > 0 { openPauses.insert(n) }
        }
    }

    private func streamWords(_ s: CausalWhisperStream) -> [String] {
        var w = Self.words(s.text)
        if handoverDropsFirst, !w.isEmpty { w.removeFirst() }
        return w
    }

    private static func words(_ text: String) -> [String] { text.split(separator: " ").map(String.init) }
}
