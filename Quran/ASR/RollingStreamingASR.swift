import Accelerate
import Foundation

/// Live front end that follows recitation of any length with one rolling window (design: docs/rolling-window.md,
/// reference implementation: careless-whisper-quran quran/rolling_lab.py, same rules step for step).
///
/// The window grows to ~29 s (the model's absolute positions end at 30 s). Every 300 ms chunk end inside quiet is a
/// boundary candidate, confirmed once its pause lasts `minPauseMs`; the pause's text is settled once (the window state
/// there plus a chunk of silence). A boundary the main window later decodes past as the middle of a word (a stop on a
/// qalqala letter: الْقَ|ـوْلِ) is rejected. The window is cut only at its last boundary: when full, stalled, just a
/// muqatta'at, or (soft) at a pause once it is long. Handover never re-decodes: a shadow stream on a second model
/// starts the next window at every boundary and takes over caught up; when it isn't ready (or there was no pause), the
/// window is rebased instead (decoded words kept, kept audio re-encoded once with positions from 0).
nonisolated final class RollingStreamingASR: LiveASR {
    let chunkMs = 300
    private var chunk: Int { chunkMs * 16 }
    private static let sr = 16_000

    // pause detection (25 ms frames, 10 ms hop)
    static let frameLen = 400, hop = 160
    var quietDb: Float = 4          // within this of the local floor = quiet
    var floorSeconds = 10.0         // the local floor = 5th percentile of the last 10 s
    var minPauseMs = 300
    var pauseTailMs = 50            // a candidate must still be quiet this long after it
    // cuts
    var hardSeconds = 28.8          // the stream holds ~29.4 s; the settling flush needs two more chunks
    var softCutSeconds = 20.0       // 0 = off: past this, cut at a pause happening now (free, in silence; short windows decode faster)
    var stallSeconds = 6.0
    var overlapSeconds = 2.0
    var minBoundarySeconds = 1.0
    var restartOnEmpty = true
    /// A pause this long settles its words even before the window decodes past it (the reciter may have stopped).
    var settleAfterPauseMs = 1000
    var maxChunksPerPoll = 6

    static let muqattaat: Set<String> = Set("الميم الم المص الر المر كهيعص طه طسم طس يس ص حم عسق ق ن".split(separator: " ").map { StreamingText.skeleton(String($0)) })
    /// Muqatta'at the model glues onto the next word ("المالمذَلِكَ"); الر is left out (الرحمن).
    static let glued: [String] = "الم المص المر كهيعص طسم طس يس حم عسق".split(separator: " ").map { StreamingText.skeleton(String($0)) }.sorted { $0.count > $1.count }

    private var mainModel: CausalWhisperModel
    private var shadowModel: CausalWhisperModel?
    /// Skeletons of every Quran word: a glued muqatta'at is only stripped when what's left is a word and the whole isn't.
    private let quranWords: Set<String>

    // audio + per-frame energy, global sample/frame indices offset by origin
    private var audio: [Float] = []
    private var origin = 0
    private var db: [Float] = []
    private var loc: [Float] = []
    private var frameOrigin = 0
    private var lastTotal = 0

    // window
    private struct Boundary {
        var pos: Int                        // `fed` at the boundary
        var snap: CausalWhisperStream       // window state there
        var words: [String]?                // the pause's settled text
        var valid = false                   // the window decoded past it and the word it ends on didn't grow
    }
    private struct Candidate { var pos: Int; var snap: CausalWhisperStream; var runStart: Int }
    private var start = 0                   // global sample
    private var stream: CausalWhisperStream?
    private var fed = 0                     // samples of the window pushed into the stream
    private var lastText = ""
    private var changedAt = 0               // `fed` when the text last changed
    private var bounds: [Boundary] = []     // confirmed boundaries, oldest first; the last one is where a cut lands
    private var candidate: Candidate?
    private var boundaryNew = false
    private var boundaries = 0
    private var joinNext = false
    private var windowIndex = 0
    private var pauseFlush: [String]?       // the window's text settled at the current pause
    private var inPauseSince: Int?

    // shadow: the next window, from the last boundary
    private var shadow: CausalWhisperStream?
    private var shBase = 0, shFed = 0, shChanged = 0
    private var shText = ""

    // transcript
    private var finished: [String] = []          // raw committed words
    private var finishedShown: [String] = []     // muqatta'at dropped
    private var finishedOpening = true           // a surah can open right after finishedShown
    private var finishedPauses: Set<Int> = []    // indices into finishedShown
    private var openPauses: Set<Int> = []        // shown-word counts of the open window's text at its pauses
    private var finishedWaqf: [Int: WaqfEvidence] = [:]  // by index into finishedShown
    private var openWaqf: [Int: WaqfEvidence] = [:]      // by shown-word count, like openPauses

    private let log = RollingLog()

    init(model: CausalWhisperModel, shadowModel: CausalWhisperModel? = nil, quranWords: Set<String> = []) {
        mainModel = model
        self.shadowModel = shadowModel
        self.quranWords = quranWords
    }

    func reset() {
        audio = []; origin = 0; db = []; loc = []; frameOrigin = 0; lastTotal = 0
        start = 0; joinNext = false; windowIndex = 0
        restartWindow()
        finished = []; finishedShown = []; finishedOpening = true; finishedPauses = []; finishedWaqf = [:]
    }

    private var boundary: Boundary? { bounds.last }

    // MARK: energy

    private func analyze() {
        let end = origin + audio.count
        var f = frameOrigin + db.count
        let floorFrames = Int(floorSeconds * 100)
        while f * Self.hop + Self.frameLen <= end {
            let s = f * Self.hop - origin
            var ms: Float = 0
            audio.withUnsafeBufferPointer { vDSP_measqv($0.baseAddress! + s, 1, &ms, vDSP_Length(Self.frameLen)) }
            db.append(10 * log10(ms + 1e-10))
            let i = db.count - 1
            if i % 10 == 0 || loc.isEmpty {
                let w = db[max(0, i - floorFrames)...i].sorted()
                let r = 0.05 * Float(w.count - 1)
                let lo = Int(r)
                loc.append(lo + 1 < w.count ? w[lo] + (w[lo + 1] - w[lo]) * (r - Float(lo)) : w[lo])
            } else {
                loc.append(loc[i - 1])
            }
            f += 1
        }
    }

    /// Global frame `f` is quiet (3 of the 5 frames around it under the local floor + quietDb); nil until known.
    private func quiet(_ f: Int) -> Bool? {
        let i = f - frameOrigin
        guard i >= 0, i + 2 < db.count else { return nil }
        var n = 0
        for k in max(0, i - 2)...(i + 2) where db[k] < loc[k] + quietDb { n += 1 }
        return n >= 3
    }

    /// Global sample `t` is inside quiet (50 ms before it, `pauseTailMs` after). nil while those frames aren't in.
    private func inPause(_ t: Int) -> Bool? {
        let f = t / Self.hop, ahead = pauseTailMs / 10
        guard quiet(f + ahead) != nil else { return nil }
        for k in (f - 5)...(f + ahead) where quiet(k) != true { return false }
        return true
    }

    /// Length so far of the quiet run that started at frame `f0`, and whether it has ended.
    private func runLength(_ f0: Int) -> (ms: Int, ended: Bool) {
        var f = f0
        while true {
            guard let q = quiet(f) else { return ((f - f0) * 10, false) }
            if !q { return ((f - f0) * 10, true) }
            f += 1
        }
    }

    // MARK: poll

    func poll(samples: [Float], total: Int) -> CausalStreamingASR.Update {
        let newCount = min(max(0, total - lastTotal), samples.count)
        lastTotal = total
        audio += samples.suffix(newCount)
        analyze()
        var chunks = 0, ms = 0
        for _ in 0..<maxChunksPerPoll {
            guard let r = step() else { break }
            chunks += r.chunks
            if r.ms > 0 { ms = r.ms }
        }
        trim()
        return update(chunks: chunks, ms: ms)
    }

    private func update(chunks: Int, ms: Int) -> CausalStreamingASR.Update {
        let openRaw = pauseFlush ?? Self.words(lastText)
        var open = dropMuqattaat(openRaw, opening: finishedOpening).words
        // Final: committed words, the open window's words up to its last validated boundary (shown as that pause's
        // settled text, which is what a cut there commits), or all of a pause's words once it has lasted.
        var settledOpen = 0
        if pauseFlush != nil, let since = inPauseSince, fed - since >= settleAfterPauseMs * 16 {
            settledOpen = open.count
        } else if let words = bounds.last(where: \.valid)?.words {
            let valid = dropMuqattaat(words, opening: finishedOpening).words
            if valid.count <= open.count {
                open = valid + open.dropFirst(valid.count)
                settledOpen = valid.count
            }
        }
        let all = finishedShown + open
        let pauses = finishedPauses.union(openPauses.filter { $0 > 0 && $0 <= open.count }.map { finishedShown.count + $0 - 1 })
        var waqf = finishedWaqf
        for (n, e) in openWaqf where n > 0 && n <= open.count { waqf[finishedShown.count + n - 1] = e }
        // Words the decoder can no longer roll back are final too (the pause flush runs on a copy of this same
        // state, so it can only change what this leaves open).
        if let stream {
            let stable = dropMuqattaat(Array(Self.words(stream.text).prefix(stream.stableWordCount)), opening: finishedOpening).words.count
            settledOpen = max(settledOpen, min(stable, open.count))
        }
        let settled = finishedShown.count + settledOpen
        // settled (a pause) or nothing open: everything is committed; else the last word is a preview
        if pauseFlush != nil || open.isEmpty {
            return .init(committed: all, preview: [], pauseAfter: pauses, trailingSilence: true, chunks: chunks, ms: ms,
                         settled: settled, waqf: waqf)
        }
        return .init(committed: Array(all.dropLast()), preview: Array(all.suffix(1)), pauseAfter: pauses,
                     trailingSilence: false, chunks: chunks, ms: ms, settled: settled, waqf: waqf)
    }

    /// Feeds one chunk once the pause decision for its end is known. nil when waiting for audio.
    private func step() -> (chunks: Int, ms: Int)? {
        let t = start + fed + chunk
        guard let quietNow = inPause(t) else { return nil }
        if stream == nil {
            stream = newStream(mainModel)
            windowIndex += 1
        }
        guard let s = stream else { return nil }
        let lo = t - chunk - origin
        let x = Array(audio[lo..<(lo + chunk)])
        // the shadow runs on its own model, in parallel; up to 3 chunks per step while it catches up
        var chunks = 0, shChunks = 0, ms = 0
        if shadow != nil {
            let target = fed + chunk - shBase
            let done = ChunkCount()
            let group = DispatchGroup()
            DispatchQueue.global(qos: .userInitiated).async(group: group) { done.value = self.shadowAdvance(to: target, max: 3) }
            chunks = s.push(x)
            group.wait()
            shChunks = done.value
            ms = max(s.lastChunkMs, shadow?.lastChunkMs ?? 0)
        } else {
            chunks = s.push(x)
            ms = s.lastChunkMs
        }
        chunks += shChunks
        fed += chunk
        let text = s.text
        if text != lastText {
            lastText = text; changedAt = fed; pauseFlush = nil; inPauseSince = nil
            validate()
        }
        if !quietNow { inPauseSince = nil }
        boundaryNew = false
        chunks += checkCandidate()
        if quietNow, Double(fed) > minBoundarySeconds * Double(Self.sr) {
            var f = t / Self.hop
            while quiet(f - 1) == true { f -= 1 }     // start of this quiet run
            candidate = Candidate(pos: fed, snap: s.copy(), runStart: f)
            chunks += checkCandidate()
        }
        guard stream != nil else { return (chunks, ms) }    // restarted on an empty window

        let sr = Double(Self.sr)
        if let b = boundary, Self.isMuqattaat(lastText), b.pos > changedAt {
            chunks += cut(b, kind: "muqatta'at")
        } else if let b = boundary, Double(fed - changedAt) > stallSeconds * sr, !quietNow {
            chunks += cut(b, kind: String(format: "stall %.0fs", Double(fed - changedAt) / sr))
        } else if let b = boundary, b.words != nil, !boundaryNew, quietNow, fed - b.pos <= chunk,
                  softCutSeconds > 0, Double(fed) >= softCutSeconds * sr {
            // a chunk after the pause was settled, still inside it: the cut costs nothing and falls in silence
            chunks += cut(b, kind: String(format: "soft: window %.0fs, pause now", Double(fed) / sr))
        } else if Double(fed) >= hardSeconds * sr {
            if let b = boundary {
                chunks += cut(b, kind: String(format: "full, boundary %.1fs back", Double(fed - b.pos) / sr))
            } else {
                chunks += cutNoPause()
            }
        }
        return (chunks, ms)
    }

    private func newStream(_ model: CausalWhisperModel) -> CausalWhisperStream {
        let s = CausalWhisperStream(model: model, chunkMs: chunkMs)
        s.logLetters = false
        return s
    }

    // MARK: boundaries

    /// A candidate becomes a boundary once its pause has lasted `minPauseMs`; dropped if the pause ends sooner.
    private func checkCandidate() -> Int {
        guard let c = candidate else { return 0 }
        let r = runLength(c.runStart)
        if r.ms >= minPauseMs {
            candidate = nil
            return confirm(c)
        }
        if r.ended { candidate = nil }
        return 0
    }

    private func confirm(_ c: Candidate) -> Int {
        if c.snap.text.isEmpty, restartOnEmpty {
            // nothing said yet: the window just moves up to the pause
            log.write(String(format: "restart %.2fs (no text yet at a pause)", Double(start + c.pos) / Double(Self.sr)))
            start += c.pos
            restartWindow()
            return 0
        }
        var chunks = 0
        if inPauseSince == nil {
            // first boundary of this pause: settle its text once; later points of the pause hold only silence, so the
            // cut reuses these words and costs no decode
            inPauseSince = c.pos
            let snap = c.snap.copy()
            let words = flush(snap)
            chunks = 2
            pauseFlush = words
            let shown = dropMuqattaat(words, opening: finishedOpening).words
            if !shown.isEmpty {
                openPauses.insert(shown.count)
                // how sure the model is of the stopped-on word's final mark, from the same flushed state
                if shown.last == words.last, let e = snap.finalMarkEvidence() { openWaqf[shown.count] = e }
            }
        }
        let b = Boundary(pos: c.pos, snap: c.snap, words: pauseFlush)
        if let last = bounds.last, last.words != nil, last.words == b.words {
            bounds[bounds.count - 1].pos = b.pos       // same pause: move to its latest point
            bounds[bounds.count - 1].snap = b.snap
        } else {
            bounds.append(b)
        }
        boundaryNew = true
        boundaries += 1
        if shadowModel != nil { startShadow(at: c.pos) }
        return chunks
    }

    /// A boundary inside a word (a stop on a qalqala letter: زُخْرُفَ الْقَ|ـوْلِ) looks like a pause. The main window
    /// keeps decoding past it: if the word the boundary ends on grew (الق -> القول), drop it and fall back to the one
    /// before (the shadow restarts there and catches up in the background).
    private func validate() {
        while let bd = bounds.last {
            guard !bd.valid, let w = bd.words, !w.isEmpty else { return }
            let W = w.map(StreamingText.skeleton), M = Self.words(lastText).map(StreamingText.skeleton)
            let k = W.count
            guard M.count > k else { return }           // not decoded past it yet
            if M[k - 1] == W[k - 1] || !(M[k - 1].hasPrefix(W[k - 1]) && M[k - 1].count > W[k - 1].count) {
                bounds[bounds.count - 1].valid = true
                return
            }
            bounds.removeLast()
            log.write(String(format: "reject %.2fs: boundary inside a word %@ -> %@", Double(start + bd.pos) / Double(Self.sr),
                             w[k - 1], Self.words(lastText)[k - 1]))
            if let prev = bounds.last, shadowModel != nil { startShadow(at: prev.pos) } else { shadow = nil }
        }
    }

    // MARK: shadow

    private func startShadow(at base: Int) {
        guard let m = shadowModel else { return }
        shadow = newStream(m)
        shBase = base; shFed = 0; shChanged = 0; shText = ""
    }

    /// Feeds the shadow its next chunks (from its base), at most `max`, up to `target` samples. Returns chunks decoded.
    private func shadowAdvance(to target: Int, max: Int) -> Int {
        guard let sh = shadow else { return 0 }
        var n = 0, pushed = 0
        while shFed < target, pushed < max {
            let a = start + shBase + shFed - origin
            n += sh.push(Array(audio[a..<(a + chunk)]))
            shFed += chunk
            pushed += 1
            let text = sh.text
            if text != shText { shText = text; shChanged = shFed }
        }
        return n
    }

    // MARK: cuts

    /// Words of `s` after one chunk of silence (lets the decoder finish the word before the pause).
    private func flush(_ s: CausalWhisperStream) -> [String] {
        s.push([Float](repeating: 0, count: chunk + CausalWhisperStream.lookahead))
        return Self.words(s.text)
    }

    private func cut(_ b: Boundary, kind: String) -> Int {
        let t0 = Date()
        guard let s = stream else { return 0 }
        let ready = shadow != nil && shBase == b.pos && fed - b.pos - shFed <= 2 * chunk
        if !ready, rebaseWindow(s, target: b.pos / chunk, margin: 0, kind: kind + " · rebase", t0: t0) { return 0 }
        var chunks = 0
        let raw: [String]
        if let w = b.words { raw = w } else { raw = flush(b.snap.copy()); chunks += 2 }
        commit(raw, kind: kind, end: start + b.pos, ms: Int(Date().timeIntervalSince(t0) * 1000))
        if ready { chunks += shadowAdvance(to: fed - b.pos, max: .max) }    // the last chunk or two (before start moves)
        start += b.pos
        if ready, let sh = shadow, let m = shadowModel {
            // seamless handover: the shadow already decoded [boundary, now]; the models swap roles
            let (f, text, changed) = (shFed, shText, shChanged)
            shadowModel = mainModel
            mainModel = m
            restartWindow()
            stream = sh; fed = f; lastText = text; changedAt = changed
            windowIndex += 1
        } else {
            restartWindow()
        }
        return chunks
    }

    /// Keeps the window's decoded words after a word start near chunk `target` and re-encodes the kept audio once
    /// (positions from 0); the words before are committed. False when no word starts near the target.
    private func rebaseWindow(_ s: CausalWhisperStream, target: Int, margin: Int, kind: String, t0: Date) -> Bool {
        guard let r = s.rebase(target: target, marginChunks: margin) else { return false }
        commit(Self.words(r.before), kind: kind, end: start + r.dropped, ms: Int(Date().timeIntervalSince(t0) * 1000))
        start += r.dropped
        fed -= r.dropped
        changedAt = max(0, changedAt - r.dropped)
        candidate = nil; bounds = []; boundaries = 0; shadow = nil
        pauseFlush = nil; inPauseSince = nil; openPauses = []; openWaqf = [:]
        lastText = s.text
        windowIndex += 1
        return true
    }

    /// Full with no pause: cut at the quietest 200 ms in [20 s, hard] by rebasing there. Fallback (no word start
    /// near it): re-decode [start, cut] from a fresh state, next window `overlapSeconds` earlier, joined by `joinOverlap`.
    private func cutNoPause() -> Int {
        let t0 = Date()
        let f0 = (start + 20 * Self.sr) / Self.hop, f1 = (start + Int(hardSeconds * Double(Self.sr))) / Self.hop
        var best = f0, bestDb = Float.infinity
        for f in f0..<f1 {
            let i = f - frameOrigin - 10
            guard i >= 0, i + 20 <= db.count else { continue }
            var m: Float = 0
            db.withUnsafeBufferPointer { vDSP_meanv($0.baseAddress! + i, 1, &m, 20) }
            if m < bestDb { bestDb = m; best = f }
        }
        let end = best * Self.hop
        if let s = stream, rebaseWindow(s, target: (end - start) / chunk, margin: 1, kind: "no pause · rebase", t0: t0) { return 0 }
        let s = newStream(mainModel)
        let n = s.push(Array(audio[(start - origin)..<(end - origin)]))
        let raw = flush(s)
        commit(raw, kind: "no pause: dip + overlap", end: end, ms: Int(Date().timeIntervalSince(t0) * 1000))
        joinNext = true
        start = max(origin, end - Int(overlapSeconds * Double(Self.sr)))
        restartWindow()
        return n + 2
    }

    private func commit(_ raw: [String], kind: String, end: Int, ms: Int) {
        if joinNext {
            finished = Self.joinOverlap(finished, raw, settled: true)
            (finishedShown, finishedOpening) = dropMuqattaat(finished, opening: true)
        } else {
            finished += raw
            let d = dropMuqattaat(raw, opening: finishedOpening)
            let before = finishedShown.count
            finishedShown += d.words
            finishedOpening = d.opening
            for n in openPauses where n > 0 && n < d.words.count { finishedPauses.insert(before + n - 1) }
            for (n, e) in openWaqf where n > 0 && n <= d.words.count { finishedWaqf[before + n - 1] = e }
        }
        joinNext = false
        if !finishedShown.isEmpty, !kind.contains("no pause") { finishedPauses.insert(finishedShown.count - 1) }
        let sr = Double(Self.sr)
        log.write(String(format: "win%02d %7.2f-%7.2f (%5.2fs) %@ %db %dms  %@", windowIndex, Double(start) / sr, Double(end) / sr,
                         Double(end - start) / sr, kind, boundaries, ms, raw.joined(separator: " ")))
    }

    private func restartWindow() {
        stream = nil; fed = 0; lastText = ""; changedAt = 0; bounds = []; candidate = nil; boundaries = 0; boundaryNew = false
        pauseFlush = nil; inPauseSince = nil; openPauses = []; openWaqf = [:]; shadow = nil
    }

    /// Drop audio and frames well before the window (the dip cut may reach `overlapSeconds` back, the floor 10 s).
    private func trim() {
        let keepFrom = min(start - Int((overlapSeconds + 1) * Double(Self.sr)), origin + audio.count - Int((floorSeconds + 1) * Double(Self.sr)))
        guard keepFrom - origin > Self.sr * 30 else { return }
        audio.removeFirst(keepFrom - origin)
        origin = keepFrom
        let fKeep = keepFrom / Self.hop
        if fKeep > frameOrigin {
            db.removeFirst(fKeep - frameOrigin)
            loc.removeFirst(fKeep - frameOrigin)
            frameOrigin = fKeep
        }
    }

    // MARK: text

    private static func words(_ text: String) -> [String] { text.split(separator: " ").map(String.init) }

    static func isMuqattaat(_ text: String) -> Bool {
        let w = words(text).map(StreamingText.skeleton)
        return !w.isEmpty && w.allSatisfy { muqattaat.contains($0) }
    }

    func dropMuqattaat(_ words: [String], opening: Bool) -> (words: [String], opening: Bool) {
        Self.dropMuqattaat(words, opening: opening, quranWords: quranWords)
    }

    /// Muqatta'at are never transcribed. Dropped where a surah opens (`opening`: transcript start, after the basmala):
    /// as words, glued onto the basmala ("الرَّحِيمِالمَّ"), or glued onto the next word ("المالمذَلِكَ", only when the
    /// rest is a Quran word and the whole isn't). Not elsewhere: "الم" is also ألم, a window can start at المؤمنين.
    static func dropMuqattaat(_ words: [String], opening: Bool = true, quranWords: Set<String> = []) -> (words: [String], opening: Bool) {
        let basmalaEnd = "الرحيم"
        var out: [String] = []
        var opening = opening
        for word in words {
            var w = word
            var sk = StreamingText.skeleton(w)
            if opening, muqattaat.contains(sk) { continue }
            if sk.hasPrefix(basmalaEnd), muqattaat.contains(String(sk.dropFirst(basmalaEnd.count))) {
                out.append(StreamingText.joinClusters(w, basmalaEnd.count))
                opening = true
                continue
            }
            if opening, !quranWords.isEmpty, !quranWords.contains(sk) {
                var k = 0, stripped = true
                while stripped {
                    stripped = false
                    for m in glued where sk.dropFirst(k).hasPrefix(m) && sk.count > k + m.count {
                        k += m.count
                        stripped = true
                        break
                    }
                }
                if k > 0, quranWords.contains(String(sk.dropFirst(k))) {
                    let prefix = StreamingText.joinClusters(w, k).unicodeScalars.count
                    w = String(String.UnicodeScalarView(w.unicodeScalars.dropFirst(prefix)))
                    sk = String(sk.dropFirst(k))
                }
            }
            out.append(w)
            opening = sk == basmalaEnd
        }
        return (out, opening)
    }

    /// Port of live_mic.py `join_overlap`: aligns head's last `window` words with new's first `window` (fuzzy on
    /// skeletons, monotonic) and joins at the last pair both agree on. Unlike Python, inner pairs need sim >= 0.8.
    static func joinOverlap(_ head: [String], _ new: [String], settled: Bool, window: Int = 6) -> [String] {
        guard !head.isEmpty else { return new }
        let base = max(0, head.count - window)
        let a = head[base...].map(StreamingText.skeleton), b = new.prefix(window).map(StreamingText.skeleton)
        var best = [[(Double, (Int, Int)?)]](repeating: [(Double, (Int, Int)?)](repeating: (0, nil), count: b.count + 1), count: a.count + 1)
        if !a.isEmpty, !b.isEmpty {
            for i in 1...a.count {
                for j in 1...b.count {
                    var cand = best[i - 1][j].0 >= best[i][j - 1].0 ? best[i - 1][j] : best[i][j - 1]
                    let sim = StreamingText.similarity(a[i - 1], b[j - 1])
                    // a loose match only for the edge words (head's last, new's first: maybe cut mid-word); else a chain
                    // of look-alikes (التي/الذين, الناس/آمنوا, والحجارة/الصالحات) outweighs the one true pair
                    let minSim = i == a.count || j == 1 ? 0.6 : 0.8
                    if sim >= minSim, best[i - 1][j - 1].0 + sim > cand.0 { cand = (best[i - 1][j - 1].0 + sim, (i - 1, j - 1)) }
                    best[i][j] = cand
                }
            }
        }
        guard let (i, j) = best[a.count][b.count].1 else { return settled ? head + new : head }
        var word = head[base + i]
        if base + i == head.count - 1 {
            let key = { (w: String) in (StreamingText.skeleton(w).count, w.count) }
            if key(new[j]) > key(word) { word = new[j] }
        }
        return Array(head[..<(base + i)]) + [word] + Array(new[(j + 1)...])
    }
}

/// Result slot for the shadow's parallel step (read after the group is waited on).
private nonisolated final class ChunkCount: @unchecked Sendable { var value = 0 }

/// Live ASR front end used by `RecitationSession`.
nonisolated protocol LiveASR: AnyObject {
    var chunkMs: Int { get }
    func reset()
    func poll(samples: [Float], total: Int) -> CausalStreamingASR.Update
}

extension CausalStreamingASR: LiveASR {}

/// Rolling-window log: stdout and $TMPDIR/quran-rolling.log (for reviewing a live session afterwards).
nonisolated final class RollingLog {
    private let url = FileManager.default.temporaryDirectory.appendingPathComponent("quran-rolling.log")

    init() {
        try? Data().write(to: url)
        print("[rolling] log: \(url.path)")
    }

    func write(_ line: String) {
        print("[rolling] \(line)")
        guard let h = try? FileHandle(forWritingTo: url) else { return }
        h.seekToEndOfFile()
        h.write(Data((line + "\n").utf8))
        try? h.close()
    }
}
