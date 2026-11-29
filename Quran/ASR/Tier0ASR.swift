import Accelerate
import CWhisper
import Foundation

/// Unbounded live transcription: a chain of causal windows joined at word boundaries. Port of tier0/stream.py (cpp
/// backend) in careless-whisper-quran; read its docs/tier0-longform-streaming.md before changing the handover.
nonisolated final class Tier0ASR {
    private static let sampleRate = 16_000
    private static let block = 4_800           // 300 ms = 15 encoder frames
    private static let lookahead = 40          // samples the streaming mel needs per block
    private static let lookBack = 8            // tokens re-checked each block
    private static let maxNewTokens = 8
    private static let maxTokens = 300
    private static let catchUpBlocks = 4
    private static let shadowStart = 15 * sampleRate
    private static let keepLo = 6 * sampleRate
    private static let keepHi = 11 * sampleRate
    private static let hardCut = 26 * sampleRate
    private static let promptTokens = 32
    private static let accept: Float = 0.85
    private static let leadIn = 6_400          // 400 ms of noise before a new window's first sample
    private static let settleBlocks = 2.0
    private static let tailTokens = 2

    /// One whisper context as a causal-encoder window (`CppEnc`).
    private final class Encoder {
        let model: CausalWhisperModel
        private var mel: StreamingMel
        private var melRows: [[Float]]
        private(set) var melBlocks = 0
        private var framesDone = 0
        private(set) var blocks = 0

        init(model: CausalWhisperModel) {
            self.model = model
            mel = StreamingMel(nMels: model.nMels, filters: model.melFilters)
            melRows = Array(repeating: [], count: model.nMels)
        }

        func available(_ samples: Int) -> Int { max(0, (samples - Tier0ASR.lookahead) / Tier0ASR.block) }

        /// Encodes up to `maxBlocks` new blocks; `audio(lo, hi)` is this window's audio. Returns blocks fed.
        func feed(samples: Int, maxBlocks: Int = 99, audio: (Int, Int) -> [Float]) -> Int {
            var done = 0
            while done < maxBlocks, melBlocks < available(samples) {
                let k = melBlocks
                let lo = k == 0 ? 0 : k * Tier0ASR.block + Tier0ASR.lookahead
                let (data, n) = mel.push(audio(lo, (k + 1) * Tier0ASR.block + Tier0ASR.lookahead))
                for m in 0..<model.nMels { melRows[m] += data[m * n..<(m + 1) * n] }
                melBlocks += 1
                done += 1
                if k > 0 { encode() }  // the first two blocks are encoded together
            }
            return done
        }

        private func encode() {
            let nLen = melRows[0].count
            let nCtx = nLen / 2
            var flat = [Float](repeating: 0, count: model.nMels * nLen)
            flat.withUnsafeMutableBufferPointer { dst in
                for m in 0..<model.nMels {
                    melRows[m].withUnsafeBufferPointer { src in
                        (dst.baseAddress! + m * nLen).update(from: src.baseAddress!, count: nLen)
                    }
                }
            }
            let f0 = framesDone < 30 ? 0 : 15 * (framesDone / 15)
            model.lock.lock()
            defer { model.lock.unlock() }
            _ = flat.withUnsafeBufferPointer { whisper_set_mel_with_state(model.context, model.state, $0.baseAddress, Int32(nLen), Int32(model.nMels)) }
            guard whisper_encode_stream_with_state(model.context, model.state, Int32(f0), Int32(nCtx), 15, 1, 4) == 0 else {
                print("[tier0] encode failed at frames \(f0)..<\(nCtx)")
                return
            }
            framesDone = nCtx
            blocks = nCtx / 15
        }

        /// Decoder pass over `tokens` from position `nPast`; returns the logits rows of tokens `firstRow...` (row 0 = token
        /// `firstRow`), valid until the next call.
        func decode(_ tokens: [Int32], nPast: Int, firstRow: Int = 0) -> UnsafePointer<Float>? {
            model.lock.lock()
            defer { model.lock.unlock() }
            let rc = tokens.withUnsafeBufferPointer {
                whisper_decode_logits_packed_with_state(model.context, model.state, $0.baseAddress, Int32(tokens.count), Int32(nPast), 4, Int32(firstRow))
            }
            guard rc == 0, let rows = whisper_get_logits_from_state(model.state) else {
                print("[tier0] decode failed")
                return nil
            }
            return UnsafePointer(rows)
        }

        /// Most likely text token (specials and timestamps masked) of row `r`.
        func best(_ rows: UnsafePointer<Float>, _ r: Int) -> Int32 {
            var value: Float = 0
            var index: vDSP_Length = 0
            vDSP_maxvi(rows + r * model.nVocab, 1, &value, &index, vDSP_Length(Int(model.eot) + 1))
            return Int32(index)
        }

        func probability(_ rows: UnsafePointer<Float>, _ r: Int, of token: Int32) -> Float {
            let row = UnsafeBufferPointer(start: rows + r * model.nVocab, count: Int(model.eot) + 1)
            let top = row.max() ?? 0
            let sum = row.reduce(Float(0)) { $0 + exp($1 - top) }
            return exp(row[Int(token)] - top) / sum
        }

        func topTokens(_ rows: UnsafePointer<Float>, _ r: Int, count: Int) -> [Int32] {
            let row = UnsafeBufferPointer(start: rows + r * model.nVocab, count: Int(model.eot) + 1)
            return row.indices.sorted { row[$0] > row[$1] }.prefix(count).map(Int32.init)
        }
    }

    /// Decoder state of one window: committed context (prompt) + hypothesis tokens.
    private final class Window {
        let id: Int
        let start: Int
        let encoder: Encoder
        let noise: [Float]
        let origin: Int        // absolute sample of window sample 0
        let prompt: [Int32]
        var tokens: [Int32]
        var born: [Double]     // encoder blocks when each token last changed, on this window's clock
        var probs: [Float]     // softmax p of each token, from the row that picked it
        var cacheCount = 0     // decoder positions in the KV cache

        init(id: Int, start: Int, encoder: Encoder, noise: [Float] = [], prompt: [Int32] = [], tokens: [Int32] = [], born: [Double] = [], probs: [Float] = []) {
            self.id = id; self.start = start; self.encoder = encoder; self.noise = noise
            origin = start - noise.count
            self.prompt = prompt; self.tokens = tokens; self.born = born; self.probs = probs
        }
    }

    private var free: [CausalWhisperModel]
    /// Lead-in noise source; tests seed it so runs repeat exactly.
    var noiseSource: any RandomNumberGenerator = SystemRandomNumberGenerator()
    private var buffer: [Float] = []
    private var bufferStart = 0                // absolute sample of buffer[0]
    private var history: [Int32] = []          // last tokens of closed windows, for prompts
    private var window: Window
    private var shadow: Window?
    private var nextWindowID = 1
    private var failed: [Int] = []             // spots that did not validate
    private var retryAt = 0
    /// Words of `window` already sent as final. Words, not tokens: a rollback can move token boundaries.
    private var emitted = 0
    /// Words closed by a cut, waiting for the next update.
    private var closed: [ASRWord] = []
    private var lastEnd: Sample = 0
    private(set) var handovers = 0

    init(model: CausalWhisperModel, shadowModel: CausalWhisperModel) {
        free = [shadowModel]
        window = Window(id: 0, start: 0, encoder: Encoder(model: model))
    }

    private var end: Int { bufferStart + buffer.count }
    private var net: CausalWhisperModel { window.encoder.model }

    /// Feeds new mic samples. Returns an update when the words may have changed, nil when no block completed.
    func push(_ samples: [Float]) -> ASRUpdate? {
        buffer += samples
        let w = window
        let fed = w.encoder.feed(samples: end - w.origin) { audio(w, $0, $1) }
        if fed > 0, w.encoder.blocks > 0 {
            step(w)
            net.keepWarm()
        }
        let cut = handover()
        let keep = min(window.start, shadow?.start ?? window.start) - Self.sampleRate
        if keep - bufferStart > 20 * Self.sampleRate {
            buffer.removeFirst(keep - bufferStart)
            bufferStart = keep
        }
        return fed > 0 || cut ? update() : nil
    }

    // MARK: Decoding

    private func prefix(_ w: Window) -> [Int32] {
        (w.prompt.isEmpty ? [] : [whisper_token_prev(w.encoder.model.context)] + w.prompt) + w.encoder.model.prefix
    }

    /// Re-checks the last `lookBack` tokens against the newest audio (rolling back at the first one the model no longer
    /// predicts), then greedily adds up to `maxNewTokens`. Only those tokens go through the decoder.
    private func step(_ w: Window) {
        let enc = w.encoder
        let pre = prefix(w)
        let p = pre.count
        let seq = pre + w.tokens
        let first = min(max(0, seq.count - Self.lookBack - 1), w.cacheCount)
        let lo = max(0, p + max(0, w.tokens.count - Self.lookBack) - 1 - first)  // first logits row read below
        guard let rows = enc.decode(Array(seq[first...]), nPast: first, firstRow: lo) else { return }
        w.cacheCount = seq.count
        var row = seq.count - first - 1 - lo
        for i in max(0, w.tokens.count - Self.lookBack)..<max(0, w.tokens.count) where enc.best(rows, p + i - 1 - first - lo) != w.tokens[i] {
            row = p + i - 1 - first - lo
            w.tokens.removeSubrange(i...)
            w.born.removeSubrange(i...)
            w.probs.removeSubrange(i...)
            w.cacheCount = p + i
            break
        }
        var last = rows
        for n in 0..<Self.maxNewTokens {
            let next = enc.best(last, row)
            guard next != enc.model.eot, w.tokens.count < Self.maxTokens else { break }
            w.tokens.append(next)
            w.born.append(Double(enc.blocks))
            w.probs.append(enc.probability(last, row, of: next))
            guard n + 1 < Self.maxNewTokens else { break }
            guard let more = enc.decode([next], nPast: w.cacheCount) else { break }
            w.cacheCount += 1
            last = more
            row = 0
        }
    }

    private func startsWord(_ token: Int32) -> Bool {
        whisper_token_to_str(net.context, token).map { $0.pointee == 0x20 } ?? false
    }

    /// Token index ranges, one per word.
    private func wordRanges(_ w: Window) -> [Range<Int>] {
        var out: [Range<Int>] = []
        var lo = 0
        for i in w.tokens.indices where i > 0 && startsWord(w.tokens[i]) {
            out.append(lo..<i)
            lo = i
        }
        if !w.tokens.isEmpty { out.append(lo..<w.tokens.count) }
        return out
    }

    // MARK: Audio

    /// Audio of a window in its own coordinates: the noise lead-in, then the stream from `start` on.
    private func audio(_ w: Window, _ lo: Int, _ hi: Int) -> [Float] {
        if w.origin + lo >= w.start {
            return Array(buffer[(w.origin + lo - bufferStart)..<(w.origin + hi - bufferStart)])
        }
        let head = Array(w.noise[lo..<min(hi, w.noise.count)])
        return hi > w.noise.count ? head + buffer[(w.start - bufferStart)..<(w.origin + hi - bufferStart)] : head
    }

    /// Room noise at the level of the quiet spot, so a window starting mid-recitation still opens like a clip.
    private func leadIn(at start: Int) -> [Float] {
        let seg = buffer[(max(start - 1_600, bufferStart) - bufferStart)..<min(start - bufferStart + 1_600, buffer.count)]
        var rms: Float = 1e-4
        if !seg.isEmpty { rms = sqrt(seg.reduce(0) { $0 + $1 * $1 } / Float(seg.count)) }
        return (0..<Self.leadIn).map { _ in
            sqrt(-2 * log(Float.random(in: Float.leastNonzeroMagnitude...1, using: &noiseSource))) * cos(2 * .pi * Float.random(in: 0..<1, using: &noiseSource)) * rms
        }
    }

    // MARK: Handover

    /// Quietest 100 ms in [now-keepHi, now-keepLo], away from spots that already failed.
    private func pickSpot() -> Int? {
        let lo = max(window.start + 3 * Self.sampleRate, end - Self.keepHi)
        let hi = end - Self.keepLo
        guard hi - lo >= Self.sampleRate else { return nil }
        let frames = (hi - lo) / 160
        let db: [Float] = (0..<frames).map { f in
            let i = lo - bufferStart + f * 160
            var power: Float = 0
            for x in buffer[i..<i + 160] { power += x * x }
            return 10 * log10(max(power / 160, 1e-10))
        }
        guard db.count >= 10 else { return nil }
        var running = db[0..<10].reduce(0, +)
        var means = [running / 10]
        for i in 10..<db.count {
            running += db[i] - db[i - 10]
            means.append(running / 10)
        }
        for index in means.indices.sorted(by: { means[$0] < means[$1] }) {
            let s = lo + index * 160 + 800
            if failed.allSatisfy({ abs(s - $0) > 12_800 }) { return s }
        }
        return nil
    }

    /// True when a cut happened.
    private func handover() -> Bool {
        let age = end - window.start
        guard let sh = shadow else {
            if age >= Self.shadowStart, end >= retryAt {
                if age >= Self.hardCut { failed = [] }  // every nearby spot failed: the window can't grow past 30 s
                if let s = pickSpot(), !free.isEmpty {
                    shadow = Window(id: nextWindowID, start: s, encoder: Encoder(model: free.removeLast()), noise: leadIn(at: s))
                    nextWindowID += 1
                }
            }
            return false
        }
        let enc = sh.encoder
        _ = enc.feed(samples: end - sh.origin, maxBlocks: age >= Self.hardCut ? 99 : Self.catchUpBlocks) { audio(sh, $0, $1) }
        guard enc.melBlocks >= enc.available(end - sh.origin) else { return false }  // still catching up
        let forced = age >= Self.hardCut
        let best = validate(sh)
        if let best, best.score >= Self.accept || forced {
            cut(sh, best)
            return true
        }
        if forced {
            cut(sh, nil)
            return true
        }
        if best != nil {  // judged and rejected
            failed.append(sh.start)
            free.append(enc.model)
            shadow = nil
            retryAt = end + Self.sampleRate
        }
        return false
    }

    /// Words of the current window that may end just before sample `s`: those that appeared within a second or so of
    /// it, else the last word before it (`s` sits in a gap).
    private func candidates(_ s: Int) -> [Int] {
        let w = window
        let t = Double(s - w.origin) / Double(Self.sampleRate)
        let ends = wordRanges(w).map { w.born[$0.upperBound - 1] * 0.3 - 0.2 }
        let before = ends.indices.filter { ends[$0] <= t + 0.8 }
        let near = before.filter { ends[$0] >= t - 1.6 }
        return near.isEmpty ? Array(before.suffix(1)) : near
    }

    /// Last tokens of finalized + window tokens before `upTo`, starting at a word.
    private func promptFor(upTo: Int) -> [Int32] {
        let seq = (history + window.tokens[..<upTo]).suffix(Self.promptTokens)
        return Array(seq.drop { !startsWord($0) })
    }

    /// Which word precedes the spot is unknown, so each candidate word is tried: the shadow runs teacher-forced on the
    /// prompt "words up to j" + the old window's own tokens after j. Nil when it is too early to judge.
    private func validate(_ sh: Window) -> (score: Float, word: Int, prompt: [Int32])? {
        let w = window
        let enc = sh.encoder
        let words = wordRanges(w)
        let safe = w.tokens.count - 6  // tail tokens may still change
        let cands = candidates(sh.start)
        if cands.isEmpty, let last = w.born.last, Double(sh.start - w.origin) / Double(Self.sampleRate) > last * 0.3 { return nil }
        var best: (score: Float, word: Int, prompt: [Int32])?
        for j in cands {
            let e = words[j].upperBound
            let n = min(24, safe - e)
            guard n >= 6 else { return nil }
            let prompt = promptFor(upTo: e)
            let pre = (prompt.isEmpty ? [] : [whisper_token_prev(enc.model.context)] + prompt) + enc.model.prefix
            guard let rows = enc.decode(pre + w.tokens[e..<e + n], nPast: 0, firstRow: pre.count - 1) else { return nil }
            var hits = (0..<n).map { enc.best(rows, $0) == w.tokens[e + $0] }
            hits[0] = hits[0] || enc.topTokens(rows, 0, count: 8).contains(w.tokens[e])  // the join's first token may lose its onset
            let score = hits[0] ? Float(hits.filter { $0 }.count) / Float(n) : 0
            if best == nil || score > best!.score { best = (score, j, prompt) }
        }
        return best ?? (0, -1, [])
    }

    private func cut(_ sh: Window, _ best: (score: Float, word: Int, prompt: [Int32])?) {
        let w = window
        let words = wordRanges(w)
        let e: Int
        let prompt: [Int32]
        var tokens: [Int32] = []
        var born: [Double] = []
        var probs: [Float] = []
        if let best, best.word >= 0 {
            e = words[best.word].upperBound
            prompt = best.prompt
            tokens = Array(w.tokens[e...])
            born = w.born[e...].map { $0 + Double(w.origin - sh.origin) / Double(Self.block) }  // same moment, new clock
            probs = Array(w.probs[e...])
        } else {  // nothing validated: hard cut
            e = w.tokens.count
            prompt = promptFor(upTo: e)
        }
        let before = words.filter { $0.upperBound <= e }
        closed += before.dropFirst(emitted).map { word($0, in: w) }
        emitted = max(0, emitted - before.count)
        history = Array((history + w.tokens[..<e]).suffix(Self.promptTokens))
        handovers += 1
        print("[tier0] handover at \(Double(end) / 16_000)s -> window starts \(Double(sh.start) / 16_000)s, agree \(best?.score ?? 0)")
        free.append(w.encoder.model)
        window = Window(id: sh.id, start: sh.start, encoder: sh.encoder, noise: sh.noise, prompt: prompt, tokens: tokens, born: born, probs: probs)
        shadow = nil
        failed = []
    }

    // MARK: Output

    private func word(_ range: Range<Int>, in w: Window) -> ASRWord {
        var bytes: [UInt8] = []
        for t in w.tokens[range] {
            guard let c = whisper_token_to_str(net.context, t) else { continue }
            bytes += UnsafeBufferPointer(start: UnsafeRawPointer(c).assumingMemoryBound(to: UInt8.self), count: strlen(c))
        }
        // a letter can be split over two byte tokens: drop a half-decoded one at the end
        let text = String(decoding: bytes, as: UTF8.self).replacingOccurrences(of: "\u{FFFD}", with: "")
            .trimmingCharacters(in: .whitespaces)
        return ASRWord(text: text,
                       start: w.origin + Int(w.born[range.lowerBound] * Double(Self.block)),
                       end: w.origin + Int(w.born[range.upperBound - 1] * Double(Self.block)),
                       confidence: w.probs[range].min() ?? 0)
    }

    /// A token is final once it has gone unchanged for `settleBlocks` blocks and is not one of the last `tailTokens`,
    /// cut back to a word start.
    private func update() -> ASRUpdate {
        let w = window
        var n = max(0, w.tokens.count - Self.tailTokens)
        while n > 0, Double(w.encoder.blocks) - w.born[n - 1] < Self.settleBlocks { n -= 1 }
        while n > 0, n < w.tokens.count, !startsWord(w.tokens[n]) { n -= 1 }
        // shortcut: a rollback into already-final tokens (about one per 3 min) keeps what was sent, only the rest revises
        let words = wordRanges(w).dropFirst(emitted)
        var final = closed
        var tentative: [ASRWord] = []
        closed = []
        for range in words {
            if range.upperBound <= n {
                final.append(word(range, in: w))
                emitted += 1
            } else {
                tentative.append(word(range, in: w))
            }
        }
        // Windows' block grids differ by up to 300 ms: keep word times monotonic across a join.
        var clock = lastEnd
        let ordered = { (x: ASRWord) -> ASRWord in
            var y = x
            y.start = max(y.start, clock)
            y.end = max(y.end, y.start)
            clock = y.end
            return y
        }
        final = final.map(ordered)
        lastEnd = clock
        tentative = tentative.map(ordered)
        return ASRUpdate(windowID: w.id, windowStart: w.start, final: final, tentative: tentative)
    }
}
