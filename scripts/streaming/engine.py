"""Streaming transcript engine: rolling-window Whisper re-decode, committed
words only ever append (local agreement), the unstable tail is a provisional
preview. Same engine drives the live debug page and the replay harness.

mode "raw" = the pre-streaming behaviour (display = latest decode verbatim),
kept as the harness baseline.
"""
from dataclasses import dataclass, field, asdict
import unicodedata
from difflib import SequenceMatcher

import numpy as np

from .decoder import SR, DECODE_DEFAULTS
from .text import (collapse_loops, has_loop, is_arabic_only, is_degenerate_word, skeleton, split_words,
                   tashkeel, tokens_to_words, tokens_to_words_t)


@dataclass
class Cfg:
    mode: str = "la"               # "raw" | "la"
    window_s: float = 8.0
    hop_s: float = 0.05            # passes run back-to-back (a pass is ~0.3 s); this only guards against spinning
    speech_gate: bool = True
    vad_floor: float = 0.012
    vad_mult: float = 3.0
    voicing: int = 2               # loud frames in the last ~1s that must also be voiced (0 = energy only)
    # local agreement: a word commits when it is identical in `agree` consecutive passes
    agree: int = 2
    agree_suspect: int = 3         # ... when the word is suspicious (low p, or next to a near-duplicate word)
    suspect_p: float = 0.9         # a word below this prob is suspicious
    dup_sim: float = 0.6           # skeleton similarity to a neighbouring word that makes it suspicious
    fast_p: float = 0.999            # a non-suspicious, non-final word with prob >= this commits after one pass (0 = off)
    hold_last: bool = True         # don't commit the hypothesis' final word until another follows / silence...
    last_p: float = 0.9            # ...unless its token prob is >= this in every agreeing pass (0 = never)
    silence_flush: bool = True     # on trailing silence, commit words agreed on by skeleton
    # guards
    guard_loops: bool = True       # a pass with an n-gram loop / degenerate word / non-Arabic text is discarded
    max_wps: float = 6.0           # words/sec sanity cap per pass
    min_p_floor: float = 0.0       # discard pass if min token prob below
    min_commit_p: float = 0.45     # a word with prob below this in the committing pass never commits
    rescue_depth: int = 4          # a non-final word identical in this many consecutive passes commits even below min_commit_p...
    rescue_p: float = 0.38         # ...if its prob is at least this (whisper's hallucinations sit at 0.17-0.35)...
    rescue_p_followed: float = 0.15  # ...or this when a confident word follows it in the same pass (real speech goes on past it,
                                     # so a word the speaker mispronounced does not freeze the stream)
    unplaced_max: int = 3          # consecutive unplaceable passes before re-anchoring on the hypothesis itself
    flush_p: float = 0.8           # trailing-silence flush path needs this prob
    final_p: float = 0.3           # when the speaker stops, words that the last `final_depth` passes agree on commit at this prob
    final_depth: int = 3
    min_mean_p: float = 0.0        # discard a pass whose mean word prob is below this
    p_commit: float = 0.0          # a word needs min token prob >= this (in every agreeing pass) to commit
    # provisional tail: what the recognizer currently hears past the committed text, shown lighter and
    # allowed to change. Letters (with diacritics) that consecutive passes agree on; no Quran text involved.
    provisional: bool = True
    prov_p: float = 0.9            # a provisional word needs this token prob...
    prov_single_p: float = 0.99    # ...and is shown after one pass if its prob is >= this, else two passes must agree
    prov_min_letters: int = 2      # a partial word is shown once this many letters agree
    prov_max: int = 3              # at most this many provisional words
    prov_hyst: int = 4             # passes a conflicting provisional must persist before replacing the shown one
    pad_to_window: bool = True     # left-pad short (cold start) windows with silence up to pad_s
    pad_s: float = 0.0             # padded length in s (0 = window_s)
    max_bad_frac: float = 0.3      # pass discarded when more than this fraction of words is non-Arabic/degenerate
    # window start (cut). "fixed" = the last window_s of audio. Otherwise the window starts at the start of the
    # `cut_words`-th last committed word, so the model never sees a clipped first word:
    #   "dtw"    word starts from DTW token timestamps (shim run with QT_TS=dtw)
    #   "commit" word start estimated as (commit time - commit_lag_s), no timestamps
    # `cut_snap_s` > 0 moves the cut to the quietest point within +-that many seconds. The window is left-padded
    # with silence to pad_s (0 = window_s), which sets the encoder cost.
    cut: str = "fixed"
    cut_words: int = 2
    cut_lead_s: float = 0.1        # audio kept before the word's start
    cut_snap_s: float = 0.0
    commit_lag_s: float = 1.0
    # decode params (see decoder.DECODE_DEFAULTS)
    decode: dict = field(default_factory=dict)

    def decode_params(self, prompt: str) -> dict:
        return {**DECODE_DEFAULTS, **self.decode, "prompt": prompt}


def frame_energies(samples: np.ndarray, floor: float, mult: float):
    frame = 1600
    w = samples[-SR * 8:]
    if len(w) < frame:
        return None
    n = len(w) // frame
    fr = w[len(w) - n * frame:].reshape(n, frame)[::-1]  # newest first
    rms = np.sqrt((fr ** 2).mean(axis=1))
    return rms, max(floor, rms.min() * mult)


def _voiced(frame: np.ndarray, min_peak: float = 0.5) -> bool:
    """Periodicity (50-400 Hz normalised autocorrelation peak): recitation is
    mostly voiced vowels, noise / clicks / hum-free silence are not."""
    x = frame - frame.mean()
    e = float(x @ x)
    if e <= 1e-9:
        return False
    n = len(x)
    ac = np.correlate(x, x, mode="full")[n - 1:n + 321]
    return bool(ac[40:321].max() / e > min_peak)


def has_recent_speech(samples, floor=0.012, mult=3.0, voicing=2) -> bool:
    """Energy above the window's noise floor in the last ~1s, and (voicing > 0)
    at least that many voiced 100 ms frames among the loud ones."""
    r = frame_energies(samples, floor, mult)
    if r is None:
        return False
    rms, thr = r
    loud = [i for i in range(min(10, len(rms))) if rms[i] > thr]
    if not loud:
        return False
    if not voicing:
        return True
    w = samples[-SR * 8:]
    n = len(w) // 1600
    fr = w[len(w) - n * 1600:].reshape(n, 1600)[::-1]
    return sum(_voiced(fr[i]) for i in loud) >= voicing


def snap_quiet(samples: np.ndarray, total: int, cs: int, radius_s: float) -> int:
    """Quietest 20 ms point within +-radius_s of absolute sample cs (the buffer ends at absolute sample `total`)."""
    base = total - len(samples)
    lo = max(0, cs - int(radius_s * SR) - base)
    hi = min(len(samples), cs + int(radius_s * SR) - base)
    fr = 320
    if hi - lo < 2 * fr:
        return cs
    seg = samples[lo:hi]
    n = len(seg) - fr
    e = np.convolve(seg ** 2, np.ones(fr), mode="valid")[: n + 1]
    return base + lo + int(np.argmin(e)) + fr // 2


def has_trailing_silence(samples, floor=0.012, mult=3.0) -> bool:
    r = frame_energies(samples, floor, mult)
    return r is not None and len(r[0]) >= 4 and not bool((r[0][:4] > r[1]).any())


@dataclass
class Update:
    ms: int
    raw: str
    committed_new: list
    preview: list
    skipped: str = ""      # why the pass was ignored, if it was
    trailing_silence: bool = False
    cur: list = field(default_factory=list)    # hypothesis words past the committed tail (after placement)
    n_before: int = 0                           # committed words before this pass
    why: str = ""                               # why the first uncommitted word of this pass was not committed


def clusters(word: str) -> list[str]:
    """Letter + its diacritics, tashkeel-normalised: the unit two passes must agree on."""
    out = []
    for ch in tashkeel(word):
        if unicodedata.category(ch).startswith("M") and out:
            out[-1] += ch
        else:
            out.append(ch)
    return out


def join_clusters(word: str, n: int) -> str:
    """The first n letter clusters of `word` as written (not normalised)."""
    out, k = "", 0
    for ch in word:
        if not unicodedata.category(ch).startswith("M"):
            if k == n:
                break
            k += 1
        out += ch
    return out


def lcp(a: list, b: list) -> int:
    n = 0
    while n < len(a) and n < len(b) and a[n] == b[n]:
        n += 1
    return n


class StreamingEngine:
    def __init__(self, decoder, cfg: Cfg | None = None):
        self.decoder = decoder
        self.cfg = cfg or Cfg()
        self.reset()

    def reset(self):
        self.committed: list[str] = []
        self._commit_total: list[int] = []     # samples received when each word committed
        self._word_start: list[int] = []       # absolute sample where each committed word starts (cut modes)
        self._cut_idx: dict[int, int] = {}     # pass total -> index of the first committed word inside its window
        self._pass_starts: dict[int, list[int]] = {}   # pass total -> absolute start sample of each hypothesis word
        self.cut_log: list[tuple[int, float, float]] = []   # (pass, window s, cut_idx)
        self._conflict = 0
        self._unplaced = 0                      # consecutive passes that could not be placed
        self.preview: list[str] = []
        self._hist: list[tuple[list[str], list[float], int, int]] = []   # recent passes (words, probs), newest last
        self._last_total = 0
        self._last_commit_total = 0
        self.passes = 0
        self._finalized = True                  # nothing decoded since the last end-of-utterance finalize
        self._last_raw = ""

    # --- alignment of a fresh hypothesis against what is already committed ---
    def _place(self, hyp: list[str], total: int, win_len: int):
        """Index in `hyp` where words beyond the committed tail start, or None
        if the hypothesis can't be placed. Semi-global edit alignment of the
        committed tail against `hyp`: a later pass may disagree with an
        already-committed word (committed words are never rewritten, but the
        stream must not stall on the disagreement)."""
        # Committed words spoken before this pass's window began can't be in
        # `hyp` (a word is committed ~1s after it is spoken).
        ci = self._cut_idx.get(total)
        if ci is not None:                     # the window started on a committed word: everything from it on is inside
            vis = list(range(ci, len(self.committed)))
        else:
            win_start = total - win_len
            if win_start > 0:                  # the window has scrolled: its first ~1.5 s of words are gone
                win_start += int(1.5 * SR)
            vis = [i for i in range(len(self.committed)) if self._commit_total[i] > win_start]
        if not vis:
            return 0
        c = [skeleton(self.committed[i]) for i in vis][-6:]
        h = [skeleton(w) for w in hyp]
        n, m = len(c), len(h)

        def sub(a, b):
            return 0.0 if a == b else 1.0 - 0.6 * SequenceMatcher(None, a, b).ratio()

        # D[i][j]: min cost aligning c[:i] to a hyp substring ending at j (free start in hyp)
        INF = 1e9
        D = [[INF] * (m + 1) for _ in range(n + 1)]
        for j in range(m + 1):
            D[0][j] = 0.0
        for i in range(1, n + 1):
            D[i][0] = float(i)
            for j in range(1, m + 1):
                D[i][j] = min(D[i - 1][j - 1] + sub(c[i - 1], h[j - 1]), D[i - 1][j] + 1.0, D[i][j - 1] + 1.0)
        best_j, best = None, INF
        for j in range(m + 1):
            if D[n][j] <= best:  # ties -> later position
                best, best_j = D[n][j], j
        # must be mostly the same words (exact matches carry the evidence)
        if best_j is not None and best <= 0.35 * n + 0.01 and (n < 2 or best < n - 0.5):
            return best_j
        scrolled = (total - self._last_commit_total) >= (self.cfg.window_s - 1.0) * SR
        return 0 if scrolled else None

    def poll(self, samples: np.ndarray, total: int) -> Update | None:
        """Called whenever new audio may be available; decodes (blocking) if
        warranted. `samples` = rolling buffer, `total` = samples ever received."""
        cfg = self.cfg
        if len(samples) == 0 or total - self._last_total < int(cfg.hop_s * SR):
            return None
        self._last_total = total
        if cfg.speech_gate and not has_recent_speech(samples, cfg.vad_floor, cfg.vad_mult, cfg.voicing):
            return self._finalize(total)      # the speaker stopped: no more passes will come, settle the tail
        silence = has_trailing_silence(samples, cfg.vad_floor, cfg.vad_mult)
        win = samples[-int(SR * cfg.window_s):]
        cut_idx = None
        if cfg.cut != "fixed" and len(self._word_start) >= cfg.cut_words:
            k = len(self.committed) - cfg.cut_words
            cs = self._word_start[k] - int(cfg.cut_lead_s * SR)
            if cfg.cut_snap_s:
                cs = snap_quiet(samples, total, cs, cfg.cut_snap_s)
            if cs > total - len(win):
                win = samples[len(samples) - (total - cs):]
                cut_idx = k
        if cut_idx is not None:
            self._cut_idx[total] = cut_idx
        self.cut_log.append((self.passes, len(win) / SR, -1 if cut_idx is None else cut_idx))
        real_len = len(win)                    # audio actually in the window (before silence padding)
        pad_len = int(SR * (cfg.pad_s or cfg.window_s))
        if cfg.pad_to_window and len(win) < pad_len:
            win = np.concatenate([np.zeros(pad_len - len(win), dtype=np.float32), win])
        origin = total - len(win)              # absolute sample of win[0] (the padded window)
        d = self.decoder.decode(win, cfg.decode_params(""))      # never a prompt: nothing but the audio conditions the decode
        self._finalized = False
        self._last_raw = d.text
        self.passes += 1
        if d.tokens:
            wpt = tokens_to_words_t(d.tokens)
        else:
            wpt = [(w, 1.0, None) for w in split_words(d.text)]
        words = [w for w, _, _ in wpt]
        probs = [p for _, p, _ in wpt]
        # absolute start sample of each word: DTW time, else None (commit modes fill in a commit-time estimate)
        wstarts = [None if t is None else origin + int(t) * 160 for _, _, t in wpt]
        self._pass_starts[total] = wstarts
        if cfg.mode == "raw":
            self.preview = words
            return Update(d.ms, d.text, [], words, trailing_silence=silence)

        skipped = ""
        if cfg.guard_loops:
            # Isolated bad words become unique placeholders: they can never
            # agree across passes, so nothing past one commits, but the rest
            # of the pass is still usable. Loops / mostly-bad passes are dropped.
            bad = [not is_arabic_only(w) or is_degenerate_word(w) for w in words]
            if has_loop([skeleton(w) for w, b in zip(words, bad) if not b]):
                skipped = "loop"
            elif words and sum(bad) > cfg.max_bad_frac * len(words):
                skipped = "non-arabic"
            else:
                words = [f"\0?{self.passes}.{i}" if b else w for i, (w, b) in enumerate(zip(words, bad))]
        if not skipped and len(words) > cfg.max_wps * (len(win) / SR):
            skipped = "too-many-words"
        if not skipped and cfg.min_mean_p and probs and sum(probs) / len(probs) < cfg.min_mean_p:
            skipped = "low-mean-p"
        if not skipped and cfg.min_p_floor and d.min_p < cfg.min_p_floor:
            skipped = "low-p"
        if skipped:
            self._hist = []
            return Update(d.ms, d.text, [], [], skipped, silence)

        start = self._place(words, total, real_len)
        if start is None:
            self._unplaced += 1
            if self._unplaced >= cfg.unplaced_max:
                # The committed tail keeps contradicting the model (or is mostly outside the window): re-anchor
                # on the hypothesis, skipping its leading words that just repeat the committed tail.
                tail = [skeleton(w) for w in self.committed[-6:]]
                h = [skeleton(w) for w in words]
                start = 0
                for k in range(min(len(tail), len(h)), 0, -1):
                    if h[:k] == tail[-k:]:
                        start = k
                        break
                self._unplaced = 0
        else:
            self._unplaced = 0
        if start is None:
            self._hist = []
            return Update(d.ms, d.text, [], [], "unplaceable", silence)
        cur, cur_p = words[start:], probs[start:]

        # agreement depth per word: in how many consecutive recent passes
        # (this one included) the word, and everything before it, was identical
        # (tashkeel-exact).
        ct = [tashkeel(w) for w in cur]
        lcps = []
        for hw, hp, htotal, hlen in reversed(self._hist):
            ps = self._place(hw, htotal, hlen)
            if ps is None:
                break
            lcps.append((lcp(ct, [tashkeel(w) for w in hw[ps:]]), hp[ps:]))
        sk = [skeleton(w) for w in cur]

        def need(i):
            """Consecutive passes that must agree on cur[i] before it commits."""
            n = cfg.agree
            dup = False
            for nb in (i - 1, i + 1):
                if 0 <= nb < len(cur) and SequenceMatcher(None, sk[i], sk[nb]).ratio() >= cfg.dup_sim:
                    dup = True
            if i == 0 and self.committed:
                if SequenceMatcher(None, sk[0], skeleton(self.committed[-1])).ratio() >= cfg.dup_sim:
                    dup = True
            if dup or cur_p[i] < cfg.suspect_p:
                return max(n, cfg.agree_suspect)
            if cfg.fast_p and cur_p[i] >= cfg.fast_p:
                return 1
            return n

        def depth_of(i):
            depth = 1
            for lc, hp in lcps:
                if lc > i:
                    depth += 1
                else:
                    break
            return depth

        stable = 0
        while stable < len(cur):
            i = stable
            if cur[i].startswith("\0"):
                break
            depth = depth_of(i)
            if depth < need(i):
                break
            if cur_p[i] < cfg.min_commit_p and not (
                    depth >= cfg.rescue_depth and i < len(cur) - 1
                    and cur_p[i] >= (cfg.rescue_p_followed if any(q >= cfg.min_commit_p for q in cur_p[i + 1:]) else cfg.rescue_p)):
                break
            if cfg.p_commit and (cur_p[i] < cfg.p_commit or any(hp[i] < cfg.p_commit for lc, hp in lcps[:depth - 1])):
                break
            stable += 1

        if silence and cfg.silence_flush and lcps and not cur[stable:stable + 1] == []:
            # trailing silence: the utterance is over, accept skeleton-agreed words
            hw, _, ht, hl = self._hist[-1]
            prev_sk = [skeleton(w) for w in hw[self._place(hw, ht, hl) or 0:]]
            n = lcp(sk, prev_sk)
            while stable < min(n, len(cur)) and not cur[stable].startswith("\0") and cur_p[stable] >= max(cfg.p_commit, cfg.flush_p):
                stable += 1
        if cfg.hold_last and not silence and cur and stable >= len(cur):
            i = len(cur) - 1
            depth = depth_of(i)
            if not (cfg.last_p and cur_p[i] >= cfg.last_p and all(hp[i] >= cfg.last_p for lc, hp in lcps[:depth - 1])):
                stable = i

        why = ""
        if stable < len(cur):
            i = stable
            if cur[i].startswith("\0"):
                why = "bad-word"
            elif cur_p[i] < cfg.min_commit_p:
                why = "min-p"
            else:
                why = "agreement/hold"
        new = cur[:stable]
        if new:
            self.committed += new
            self._commit_total += [total] * len(new)
            self._last_commit_total = total
            self._add_starts(wstarts[start:start + len(new)], len(new), total)
        prev_cur = []
        if self._hist:
            hw, _, ht, hl = self._hist[-1]
            ps = self._place(hw, ht, hl)
            prev_cur = hw[ps:] if ps is not None else []
        self._hist.append((words, probs, total, real_len))
        self._hist = self._hist[-4:]
        if cfg.provisional:
            self._update_provisional(cur, cur_p, stable, prev_cur)
        else:
            self.preview = []
        return Update(d.ms, d.text, new, list(self.preview), skipped, silence, list(cur), len(self.committed) - len(new), why)

    def _add_starts(self, starts, n: int, total: int):
        """Record the start sample of `n` newly committed words (DTW time; commit time minus a lag when unknown)."""
        est = total - int(self.cfg.commit_lag_s * SR)
        starts = list(starts) + [None] * (n - len(starts))
        for st in starts[:n]:
            self._word_start.append(est if (st is None or self.cfg.cut == "commit") else st)

    def _finalize(self, total: int) -> "Update | None":
        """End of utterance (the speech gate closed, so no further pass will run): commit the words still waiting in
        the last pass that the last two passes agree on (letters only), at a lower prob than while speaking. Without
        this the last word of a recitation, trailing off with low confidence, never leaves the provisional tail.
        Only words the recognizer already produced twice are committed, so silence cannot add text."""
        cfg = self.cfg
        if self._finalized or not self._hist:
            return None
        self._finalized = True
        hw, hp, ht, hl = self._hist[-1]
        ps = self._place(hw, ht, hl)
        if ps is None:
            return None
        cur, cur_p = hw[ps:], hp[ps:]
        # skeleton of this word in each of the passes before (newest first), placed against the committed tail
        prevs = []
        for pw, _, pt, pl in reversed(self._hist[:-1]):
            pps = self._place(pw, pt, pl)
            if pps is None:
                break
            prevs.append([skeleton(w) for w in pw[pps:]])
        stable = 0
        while stable < len(cur) and not cur[stable].startswith("\0"):
            depth = 1
            for pv in prevs:
                if stable < len(pv) and pv[stable] == skeleton(cur[stable]):
                    depth += 1
                else:
                    break
            # a word the speaker just said has been in every pass since; a word seen in the last pass or two only
            # is what whisper makes up when the audio ends abruptly
            if depth < cfg.final_depth or cur_p[stable] < cfg.final_p:
                break
            stable += 1
        new = cur[:stable]
        n_before = len(self.committed)
        if new:
            self.committed += new
            self._commit_total += [total] * len(new)
            self._last_commit_total = total
            self._add_starts(self._pass_starts.get(ht, [])[ps:ps + len(new)], len(new), total)
        self.preview = self.preview[len(new):]      # what was shown but not settled stays (it was heard); never drop shown text
        return Update(0, self._last_raw, new, list(self.preview), "", True, list(cur), n_before, "end-of-utterance")

    def _update_provisional(self, cur, cur_p, stable, prev_cur):
        """Lighter in-progress tail: the words (and the letters of the last, still-being-recited word)
        that the recognizer is sure of, with hysteresis so a conflicting guess has to persist before it
        replaces what is on screen. A word needs prob >= prov_p and either one very confident pass
        (prov_single_p) or the same letters, diacritics included, in two consecutive passes."""
        cfg = self.cfg
        cands = []
        for i in range(stable, min(len(cur), stable + cfg.prov_max)):
            w = cur[i]
            if w.startswith("\0"):
                break
            if cur_p[i] >= cfg.prov_single_p:
                cands.append(w)
                continue
            if cur_p[i] < cfg.prov_p or i >= len(prev_cur):
                break
            a, b = clusters(prev_cur[i]), clusters(w)
            n = 0
            while n < min(len(a), len(b)) and a[n] == b[n]:
                n += 1
            if n == len(a) == len(b):
                cands.append(w)
                continue
            if n >= cfg.prov_min_letters:
                cands.append(join_clusters(w, n))
            break
        old = self.preview
        # drop old words that just got committed
        k = 0
        while k < len(old) and k < stable and skeleton(cur[k]).startswith(skeleton(old[k])):
            k += 1
        old = old[k:] if k else old
        if self._ext(old, cands) or not old:
            self.preview, self._conflict = cands, 0
        else:
            self._conflict += 1
            if self._conflict >= cfg.prov_hyst:
                self.preview, self._conflict = cands, 0
            else:
                self.preview = old

    @staticmethod
    def _ext(old, new):
        """new only extends old (same words, last one may grow by letters)."""
        if len(new) < len(old):
            return False
        for i, o in enumerate(old):
            so, sn = skeleton(o), skeleton(new[i])
            if i < len(old) - 1 or len(new) > len(old):
                if so != sn:
                    return False
            elif not sn.startswith(so):
                return False
        return True

    def display(self) -> list[str]:
        return (self.committed + self.preview) if self.cfg.mode == "la" else list(self.preview)

    def config_dict(self):
        return asdict(self.cfg)
