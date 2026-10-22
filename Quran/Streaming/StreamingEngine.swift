import Foundation

/// One Whisper text token: raw UTF-8 bytes (a letter may be split across two byte-level tokens) and its probability.
nonisolated struct StreamingToken: Equatable {
    var bytes: [UInt8]
    var p: Float
}

nonisolated struct StreamingDecode {
    var text: String
    var minP: Float
    var ms: Int
    var tokens: [StreamingToken]
}

nonisolated protocol StreamingDecoder {
    /// Blocking full decode of `samples` (16 kHz mono), no prompt.
    func decode(_ samples: [Float]) -> StreamingDecode
}

nonisolated struct StreamingConfig {
    var windowSeconds = 8.0
    var hopSeconds = 0.05           // passes run back to back; only guards against spinning
    var speechGate = true
    var vadFloor: Float = 0.012
    var vadMult: Float = 3
    var voicing = 2
    // local agreement
    var agree = 2
    var agreeSuspect = 3
    var suspectP: Float = 0.9
    var dupSim = 0.6
    var fastP: Float = 0.999
    var holdLast = true
    var lastP: Float = 0.9
    var silenceFlush = true
    // guards
    var guardLoops = true
    var maxWordsPerSecond = 6.0
    var minCommitP: Float = 0.45
    var rescueDepth = 4
    var rescueP: Float = 0.38
    var rescueFollowedP: Float = 0.15
    var unplacedMax = 3
    var flushP: Float = 0.8
    var finalP: Float = 0.3
    var finalDepth = 3
    var maxBadFraction = 0.3
    // provisional tail
    var provisional = true
    var provP: Float = 0.9
    var provSingleP: Float = 0.99
    var provMinLetters = 2
    var provMax = 3
    var provHyst = 4
    var padToWindow = true
}

nonisolated struct StreamingUpdate {
    var ms: Int
    var raw: String
    var committedNew: [String]
    var preview: [String]
    var skipped = ""
    var trailingSilence = false
    var cur: [String] = []
    var curP: [Float] = []
    var hypothesis: [String] = []   // all words of the pass (before placement), for diagnostics
    var nBefore = 0
    var why = ""
}

/// Streaming transcript engine (port of scripts/streaming/engine.py): rolling-window Whisper re-decode; committed
/// words only ever append (local agreement over consecutive passes), the unstable tail is a lighter provisional
/// preview. No Quran text anywhere: the display is what the recognizer heard.
nonisolated final class StreamingEngine {
    private typealias Pass = (words: [String], probs: [Float], total: Int, len: Int)
    private static let sampleRate = 16_000
    private static let invalidPrefix = "\u{0}"

    let decoder: StreamingDecoder
    var cfg: StreamingConfig

    private(set) var committed: [String] = []
    private(set) var preview: [String] = []
    private(set) var passes = 0
    private var commitTotal: [Int] = []
    private var conflict = 0
    private var unplaced = 0
    private var hist: [Pass] = []
    private var lastTotal = 0
    private var lastCommitTotal = 0
    private var finalized = true
    private var lastRaw = ""

    init(decoder: StreamingDecoder, cfg: StreamingConfig = StreamingConfig()) {
        self.decoder = decoder
        self.cfg = cfg
    }

    func reset() {
        committed = []; commitTotal = []; preview = []; hist = []
        conflict = 0; unplaced = 0; lastTotal = 0; lastCommitTotal = 0; passes = 0
        finalized = true; lastRaw = ""
    }

    var display: [String] { committed + preview }

    private typealias Text = StreamingText

    // MARK: placement

    /// Index in `hyp` where words beyond the committed tail start, or nil if it can't be placed. Semi-global edit
    /// alignment of the committed tail against `hyp` (a later pass may contradict an already committed word).
    private func place(_ hyp: [String], total: Int, winLen: Int) -> Int? {
        let sr = Self.sampleRate
        var winStart = total - winLen
        if winStart > 0 { winStart += Int(1.5 * Double(sr)) }    // the window has scrolled: its first ~1.5 s of words are gone
        let vis = committed.indices.filter { commitTotal[$0] > winStart }
        if vis.isEmpty { return 0 }
        let c = vis.map { Text.skeleton(committed[$0]) }.suffix(6).map { $0 }
        let h = hyp.map(Text.skeleton)
        let n = c.count, m = h.count

        func sub(_ a: String, _ b: String) -> Double { a == b ? 0 : 1 - 0.6 * Text.similarity(a, b) }
        let inf = 1e9
        var d = [[Double]](repeating: [Double](repeating: inf, count: m + 1), count: n + 1)
        for j in 0...m { d[0][j] = 0 }
        if n >= 1 {
            for i in 1...n {
                d[i][0] = Double(i)
                if m >= 1 {
                    for j in 1...m {
                        d[i][j] = min(d[i - 1][j - 1] + sub(c[i - 1], h[j - 1]), d[i - 1][j] + 1, d[i][j - 1] + 1)
                    }
                }
            }
        }
        var bestJ: Int?, best = inf
        for j in 0...m where d[n][j] <= best { best = d[n][j]; bestJ = j }    // ties -> later position
        if let bestJ, best <= 0.35 * Double(n) + 0.01, n < 2 || best < Double(n) - 0.5 { return bestJ }
        let scrolled = total - lastCommitTotal >= Int((cfg.windowSeconds - 1) * Double(sr))
        return scrolled ? 0 : nil
    }

    private func lcp<T: Equatable>(_ a: [T], _ b: [T]) -> Int {
        var n = 0
        while n < a.count, n < b.count, a[n] == b[n] { n += 1 }
        return n
    }

    // MARK: poll

    /// Call whenever new audio may be available; decodes (blocking) if warranted. `samples` = rolling buffer,
    /// `total` = samples ever received.
    func poll(samples: [Float], total: Int) -> StreamingUpdate? {
        let sr = Self.sampleRate
        guard !samples.isEmpty, total - lastTotal >= Int(cfg.hopSeconds * Double(sr)) else { return nil }
        lastTotal = total
        if cfg.speechGate, !StreamingSpeechGate.hasRecentSpeech(samples, floor: cfg.vadFloor, mult: cfg.vadMult, voicing: cfg.voicing) {
            return finalize(total: total)    // the speaker stopped: no more passes will come, settle the tail
        }
        let silence = StreamingSpeechGate.hasTrailingSilence(samples, floor: cfg.vadFloor, mult: cfg.vadMult)
        let windowLen = Int(Double(sr) * cfg.windowSeconds)
        var win = Array(samples.suffix(windowLen))
        let realLen = win.count
        if cfg.padToWindow, win.count < windowLen { win = [Float](repeating: 0, count: windowLen - win.count) + win }
        let d = decoder.decode(win)
        finalized = false
        lastRaw = d.text
        passes += 1
        let wp = d.tokens.isEmpty ? Text.splitWords(d.text).map { ($0, Float(1)) } : Text.tokensToWords(d.tokens)
        var words = wp.map(\.0)
        let probs = wp.map(\.1)

        var skipped = ""
        if cfg.guardLoops {
            // Isolated bad words become unique placeholders that can never agree across passes: nothing past one
            // commits, but the rest of the pass is still usable. Loops / mostly-bad passes are dropped.
            let bad = words.map { !Text.isArabicOnly($0) || Text.isDegenerateWord($0) }
            let good = zip(words, bad).filter { !$0.1 }.map { Text.skeleton($0.0) }
            if Text.hasLoop(good) {
                skipped = "loop"
            } else if !words.isEmpty, Double(bad.filter { $0 }.count) > cfg.maxBadFraction * Double(words.count) {
                skipped = "non-arabic"
            } else {
                words = words.enumerated().map { bad[$0.offset] ? "\(Self.invalidPrefix)?\(passes).\($0.offset)" : $0.element }
            }
        }
        if skipped.isEmpty, Double(words.count) > cfg.maxWordsPerSecond * Double(win.count) / Double(sr) { skipped = "too-many-words" }
        if !skipped.isEmpty {
            hist = []
            return StreamingUpdate(ms: d.ms, raw: d.text, committedNew: [], preview: [], skipped: skipped, trailingSilence: silence)
        }

        var start = place(words, total: total, winLen: realLen)
        if start == nil {
            unplaced += 1
            if unplaced >= cfg.unplacedMax {
                // The committed tail keeps contradicting the model (or is mostly outside the window): re-anchor on
                // the hypothesis, skipping its leading words that just repeat the committed tail.
                let tail = committed.suffix(6).map(Text.skeleton)
                let h = words.map(Text.skeleton)
                start = 0
                for k in stride(from: min(tail.count, h.count), through: 1, by: -1) where Array(h[..<k]) == Array(tail.suffix(k)) {
                    start = k
                    break
                }
                unplaced = 0
            }
        } else {
            unplaced = 0
        }
        guard let start else {
            hist = []
            return StreamingUpdate(ms: d.ms, raw: d.text, committedNew: [], preview: [], skipped: "unplaceable", trailingSilence: silence)
        }
        let cur = Array(words[start...]), curP = Array(probs[start...])

        // agreement depth per word: in how many consecutive recent passes (this one included) the word, and
        // everything before it, was identical (tashkeel-exact)
        let ct = cur.map(Text.tashkeel)
        var lcps: [(lcp: Int, probs: [Float])] = []
        for h in hist.reversed() {
            guard let ps = place(h.words, total: h.total, winLen: h.len) else { break }
            lcps.append((lcp(ct, h.words[ps...].map(Text.tashkeel)), Array(h.probs[ps...])))
        }
        let sk = cur.map(Text.skeleton)

        func need(_ i: Int) -> Int {
            var dup = false
            for nb in [i - 1, i + 1] where nb >= 0 && nb < cur.count && Text.similarity(sk[i], sk[nb]) >= cfg.dupSim { dup = true }
            if i == 0, let last = committed.last, Text.similarity(sk[0], Text.skeleton(last)) >= cfg.dupSim { dup = true }
            if dup || curP[i] < cfg.suspectP { return max(cfg.agree, cfg.agreeSuspect) }
            if cfg.fastP > 0, curP[i] >= cfg.fastP { return 1 }
            return cfg.agree
        }
        func depthOf(_ i: Int) -> Int {
            var depth = 1
            for l in lcps { if l.lcp > i { depth += 1 } else { break } }
            return depth
        }

        var stable = 0
        while stable < cur.count {
            let i = stable
            if cur[i].hasPrefix(Self.invalidPrefix) { break }
            let depth = depthOf(i)
            if depth < need(i) { break }
            if curP[i] < cfg.minCommitP {
                let followed = curP[(i + 1)...].contains { $0 >= cfg.minCommitP }
                let rescue = depth >= cfg.rescueDepth && i < cur.count - 1 && curP[i] >= (followed ? cfg.rescueFollowedP : cfg.rescueP)
                if !rescue { break }
            }
            stable += 1
        }

        if silence, cfg.silenceFlush, !lcps.isEmpty, stable < cur.count, let h = hist.last {
            // trailing silence: the utterance is over, accept skeleton-agreed words
            let prevSk = h.words[(place(h.words, total: h.total, winLen: h.len) ?? 0)...].map(Text.skeleton)
            let n = lcp(sk, prevSk)
            while stable < min(n, cur.count), !cur[stable].hasPrefix(Self.invalidPrefix), curP[stable] >= cfg.flushP { stable += 1 }
        }
        if cfg.holdLast, !silence, !cur.isEmpty, stable >= cur.count {
            let i = cur.count - 1
            let depth = depthOf(i)
            let sure = cfg.lastP > 0 && curP[i] >= cfg.lastP && lcps.prefix(depth - 1).allSatisfy { $0.probs[i] >= cfg.lastP }
            if !sure { stable = i }
        }

        var why = ""
        if stable < cur.count {
            if cur[stable].hasPrefix(Self.invalidPrefix) { why = "bad-word" } else if curP[stable] < cfg.minCommitP { why = "min-p" } else { why = "agreement/hold" }
        }
        let new = Array(cur[..<stable])
        if !new.isEmpty {
            committed += new
            commitTotal += [Int](repeating: total, count: new.count)
            lastCommitTotal = total
        }
        var prevCur: [String] = []
        if let h = hist.last, let ps = place(h.words, total: h.total, winLen: h.len) { prevCur = Array(h.words[ps...]) }
        hist.append((words, probs, total, realLen))
        hist = Array(hist.suffix(4))
        if cfg.provisional { updateProvisional(cur: cur, curP: curP, stable: stable, prevCur: prevCur) } else { preview = [] }
        return StreamingUpdate(ms: d.ms, raw: d.text, committedNew: new, preview: preview, skipped: skipped, trailingSilence: silence,
                               cur: cur, curP: curP, hypothesis: words, nBefore: committed.count - new.count, why: why)
    }

    // MARK: end of utterance

    /// The speech gate closed, so no further pass will run: commit the words still waiting in the last pass that the
    /// last `finalDepth` passes agree on (letters only), at a lower prob than while speaking. A word seen only in
    /// the last pass or two is what whisper makes up when the audio ends abruptly, so it is not committed.
    private func finalize(total: Int) -> StreamingUpdate? {
        guard !finalized, let last = hist.last else { return nil }
        finalized = true
        guard let ps = place(last.words, total: last.total, winLen: last.len) else { return nil }
        let cur = Array(last.words[ps...]), curP = Array(last.probs[ps...])
        var prevs: [[String]] = []
        for p in hist.dropLast().reversed() {
            guard let pps = place(p.words, total: p.total, winLen: p.len) else { break }
            prevs.append(p.words[pps...].map(Text.skeleton))
        }
        var stable = 0
        while stable < cur.count, !cur[stable].hasPrefix(Self.invalidPrefix) {
            var depth = 1
            for pv in prevs { if stable < pv.count, pv[stable] == Text.skeleton(cur[stable]) { depth += 1 } else { break } }
            if depth < cfg.finalDepth || curP[stable] < cfg.finalP { break }
            stable += 1
        }
        let new = Array(cur[..<stable])
        let before = committed.count
        if !new.isEmpty {
            committed += new
            commitTotal += [Int](repeating: total, count: new.count)
            lastCommitTotal = total
        }
        preview = Array(preview.dropFirst(new.count))    // what was shown but not settled stays (it was heard)
        return StreamingUpdate(ms: 0, raw: lastRaw, committedNew: new, preview: preview, trailingSilence: true, cur: cur, nBefore: before, why: "end-of-utterance")
    }

    // MARK: provisional tail

    /// Lighter in-progress tail: the words (and letters of the still-being-recited last word) the recognizer is
    /// sure of, with hysteresis so a conflicting guess has to persist before it replaces what is on screen.
    private func updateProvisional(cur: [String], curP: [Float], stable: Int, prevCur: [String]) {
        var cands: [String] = []
        for i in stride(from: stable, to: min(cur.count, stable + cfg.provMax), by: 1) {
            let w = cur[i]
            if w.hasPrefix(Self.invalidPrefix) { break }
            if curP[i] >= cfg.provSingleP { cands.append(w); continue }
            if curP[i] < cfg.provP || i >= prevCur.count { break }
            let a = Text.clusters(prevCur[i]), b = Text.clusters(w)
            let n = lcp(a, b)
            if n == a.count, n == b.count { cands.append(w); continue }
            if n >= cfg.provMinLetters { cands.append(Text.joinClusters(w, n)) }
            break
        }
        var old = preview
        var k = 0
        while k < old.count, k < stable, Text.skeleton(cur[k]).hasPrefix(Text.skeleton(old[k])) { k += 1 }    // just committed
        if k > 0 { old = Array(old[k...]) }
        if old.isEmpty || Self.extends(old, cands) {
            preview = cands; conflict = 0
        } else {
            conflict += 1
            if conflict >= cfg.provHyst { preview = cands; conflict = 0 } else { preview = old }
        }
    }

    /// `new` only extends `old` (same words, the last one may grow by letters).
    private static func extends(_ old: [String], _ new: [String]) -> Bool {
        guard new.count >= old.count else { return false }
        for (i, o) in old.enumerated() {
            let so = Text.skeleton(o), sn = Text.skeleton(new[i])
            if i < old.count - 1 || new.count > old.count {
                if so != sn { return false }
            } else if !sn.hasPrefix(so) {
                return false
            }
        }
        return true
    }
}
