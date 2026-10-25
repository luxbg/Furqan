#!/usr/bin/env python3
"""Replay harness: feeds each audio fixture through the streaming engine at
real-time pace (virtual clock: audio time advances by the measured decode
time, so the result equals what the mic would produce) and reports
per-fixture streaming metrics.

    python3 -m scripts.streaming.eval [--fixtures saffat,...] [--cfg '{"mode":"raw"}'] [--json out.json]
"""
import argparse
import difflib
import json
import os
import sqlite3
import statistics
import sys
import wave
from pathlib import Path

import numpy as np

from .decoder import CACHE, ROOT, SR, CachedDecoder, ShimDecoder
from .engine import Cfg, StreamingEngine, frame_energies
from .text import has_loop, skeleton, split_words, tashkeel

DB = ROOT / "Quran/Resources/quran.sqlite"
AUDIO = CACHE / "audio"
TAIL_S = 4.0  # silence fed after the audio ends (mic keeps running)


def ayah_words(surah: int, first: int, last: int) -> list[str]:
    con = sqlite3.connect(DB)
    rows = con.execute(
        "select text_imlaei_tashkeel from ayahs where surah=? and ayah_number between ? and ? order by ayah_number",
        (surah, first, last),
    ).fetchall()
    return [w for (t,) in rows for w in split_words(t)]


# name -> (wav, exact reference words | None, vocabulary words)
def fixtures():
    sajda_exact = ayah_words(32, 2, 4)
    sajda_vocab = ayah_words(32, 2, 8)
    return {
        "saffat": ("الصافات ١-٧", ayah_words(37, 1, 7), ayah_words(37, 1, 7)),
        "sajda-correct": ("Al sajadah ayah 2-4 correct", sajda_exact, sajda_vocab),
        "sajda-backtrack": ("Al Sajdah ayah 2-4 with backtracking correct", None, sajda_vocab),
        "sajda-wrong-tashkeel": ("Al Sajdah ayah 2-4 one word wrong tashkeel", None, sajda_vocab),
        "sajda-wrong-words": ("Al sajdah ayah 2-4 with backtracking wrong words and tashkeel", None, sajda_vocab),
        "fussilat": ("surah 41 ayah4 45 with mistake + backtrack in ayah 47", None, ayah_words(41, 45, 52)),
        **mistake_fixtures(),
    }


def mistake_fixtures():
    """Spliced recitations with deliberate mistakes (see mistakes.py): the reference is what was
    actually *spoken*, not the Quran text. key -> (wav name, spoken words, spoken + quran words)."""
    from .mistakes import load_spec
    return {f"m-{k}": (f"mistakes/{k}", v["spoken"], v["spoken"] + v["quran"]) for k, v in load_spec().items()}


def quran_ref(key: str):
    """The text a Quran-correcting engine would produce for this fixture (None = unknown)."""
    from .mistakes import load_spec
    if key.startswith("m-"):
        return load_spec()[key[2:]]["quran"]
    r = fixtures()[key][1]
    return r


def edit_distance(a, b) -> int:
    prev = list(range(len(b) + 1))
    for i, x in enumerate(a, 1):
        cur = [i]
        for j, y in enumerate(b, 1):
            cur.append(min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (x != y)))
        prev = cur
    return prev[-1]


def fidelity(out, spoken, quran) -> dict:
    """Does the output equal what was spoken? WER against the spoken transcript (tashkeel-exact and
    letters-only), and `quran_fixed`: output words that do not match the audio at their place but do
    match the Quran text there - the output was corrected toward the Quran (must be 0)."""
    o, s, q = ([tashkeel(w) for w in x] for x in (out, spoken, quran))
    wer = edit_distance(o, s) / max(1, len(s))
    wer_sk = edit_distance([skeleton(w) for w in out], [skeleton(w) for w in spoken]) / max(1, len(s))

    def matched(a, b):
        idx = set()
        for blk in difflib.SequenceMatcher(None, a, b, autojunk=False).get_matching_blocks():
            idx.update(range(blk.b, blk.b + blk.size))
        return idx
    not_spoken = set(range(len(o))) - matched(s, o)
    fixed = sorted(j for j in not_spoken if j in matched(q, o))
    return dict(wer=round(wer, 3), wer_letters=round(wer_sk, 3), quran_fixed=len(fixed),
                quran_fixed_words=[out[j] for j in fixed])


def load_wav(name: str) -> np.ndarray:
    """16 kHz mono float samples of a fixture (converted from the m4a with
    afconvert on first use)."""
    if name.startswith("mistakes/"):
        from .mistakes import load_mistake_wav
        return load_mistake_wav(name.split("/", 1)[1])
    wav = AUDIO / f"{name}.wav"
    if not wav.exists():
        import subprocess
        src = next((ROOT / "QuranTests/Fixtures/audio").glob(f"{name}.*"))
        AUDIO.mkdir(parents=True, exist_ok=True)
        subprocess.run(["afconvert", "-f", "WAVE", "-d", "LEI16@16000", "-c", "1", str(src), str(wav)], check=True)
    w = wave.open(str(wav))
    return np.frombuffer(w.readframes(w.getnframes()), dtype=np.int16).astype(np.float32) / 32768


def speech_spans(audio: np.ndarray):
    """(first speech time, last speech time) by the engine's own VAD."""
    fr = 1600
    n = len(audio) // fr
    rms = np.sqrt((audio[: n * fr].reshape(n, fr) ** 2).mean(axis=1))
    thr = max(0.012, rms.min() * 3)
    idx = np.nonzero(rms > thr)[0]
    return (idx[0] * 0.1, (idx[-1] + 1) * 0.1) if len(idx) else (0.0, 0.0)


def simulate(decoder, audio: np.ndarray, cfg: Cfg):
    eng = StreamingEngine(decoder, cfg)
    dur = len(audio) / SR
    padded = np.concatenate([audio, np.zeros(int(TAIL_S * SR) + SR, dtype=np.float32)])
    t = 0.0
    ems = []
    while t < dur + TAIL_S:
        total = int(t * 100) * 160
        upd = eng.poll(padded[:total][-30 * SR:], total)
        if upd:
            t += upd.ms / 1000
            ems.append(dict(t=t, ms=upd.ms, start=t - upd.ms / 1000, raw=upd.raw, new=list(upd.committed_new),
                            cur=upd.cur, n_before=upd.n_before, why=upd.why, display=eng.display(),
                            n_committed=len(eng.committed), skipped=upd.skipped, silence=upd.trailing_silence))
        else:
            t += 0.02
    return eng, ems


def oracle_times(decoder, audio, ref, window_s=14.0, step=0.2):
    """Earliest audio time at which each reference word is recognisable in a
    clean (non-streaming) decode of the audio so far (left-padded fixed
    window). Sequential: a moving pointer advances when the last (up to 3)
    complete hypothesis words match the reference just past it, so repeated
    phrases (backtracking recitations) don't match early."""
    ref_s = [skeleton(w) for w in ref]
    first = [None] * len(ref)
    ptr = -1                      # last recognised ref index
    dur = len(audio) / SR
    T = step
    while T <= dur + step:
        end = min(len(audio), int(T * SR))
        win = audio[max(0, end - int(window_s * SR)):end]
        if len(win) < int(window_s * SR):
            win = np.concatenate([np.zeros(int(window_s * SR) - len(win), dtype=np.float32), win])
        d = decoder.decode(win, {**Cfg().decode_params("")})
        hyp = [skeleton(w) for w in split_words(d.text)]
        # a fragment of the last word can't equal the full reference word, so
        # the whole hypothesis can be trusted
        for k in (3, 2, 1):
            tail = hyp[-k:]
            if len(tail) < k:
                continue
            hit = None
            for j in range(max(ptr + 1, k - 1), min(len(ref_s), ptr + 5)):
                if ref_s[j - k + 1:j + 1] == tail:
                    hit = j
                    break
            if hit is not None:
                for i in range(hit - k + 1, hit + 1):   # words skipped over stay unknown (never recognised)
                    if first[i] is None:
                        first[i] = T
                ptr = hit
                break
        T += step
    return first


def stats(xs):
    xs = [x for x in xs if x is not None]
    if not xs:
        return None
    return dict(n=len(xs), mean=round(statistics.mean(xs), 2), p50=round(pct(xs, .5), 2),
                p95=round(pct(xs, .95), 2), max=round(max(xs), 2), le07=round(sum(x <= 0.7 for x in xs) / len(xs), 2))


def word_latency(ems, final, ref, oracle, first_sp):
    """Per-word latency from the moment the word is acoustically recognisable
    (oracle) to first appearing on screen, plus where the delay is spent.

    show   = first time the word (skeleton) is visible anywhere (committed or provisional)
    exact  = first time it is visible with its final tashkeel
    commit = first time it is committed
    stages (commit path): wait for a pass to start -> inference -> model needs more audio
                          -> agreement / hold wait."""
    rs = [skeleton(w) for w in ref]
    fs = [skeleton(w) for w in final]
    ft = [tashkeel(w) for w in final]
    sm = difflib.SequenceMatcher(None, rs, fs, autojunk=False)
    commit_t, show_t, exact_t, seen_t, letters_t = {}, {}, {}, {}, {}
    n_before = 0
    for e in ems:
        for k in range(n_before, n_before + len(e["new"])):
            commit_t[k] = e["t"]
        n_before += len(e["new"])
        for j, w in enumerate(e["cur"]):           # raw hypothesis evidence (first time this pass contains the word)
            k = e["n_before"] + j
            if k < len(final) and k not in seen_t and skeleton(w) == fs[k]:
                seen_t[k] = e["t"]
        for k, w in enumerate(e["display"]):
            if k < len(final) and len(skeleton(w)) >= 2 and fs[k].startswith(skeleton(w)):
                letters_t.setdefault(k, e["t"])
            if k < len(final) and skeleton(w) == fs[k]:
                show_t.setdefault(k, e["t"])
                if tashkeel(w) == ft[k]:
                    exact_t.setdefault(k, e["t"])
    starts = [(e["start"], e["t"], e["ms"]) for e in ems]
    L = dict(letters=[], commit=[], show=[], exact=[], wait=[], infer=[], recog=[], agree=[], d_commit=[], d_show=[])
    per_word = []
    for b in sm.get_matching_blocks():
        for i in range(b.size):
            o = oracle[b.a + i] if oracle is not None else None
            k = b.b + i
            if k not in commit_t:
                continue
            if o is not None:
                L["commit"].append(commit_t[k] - o)
                if k in letters_t:
                    L["letters"].append(letters_t[k] - o)
                if k in show_t:
                    L["show"].append(show_t[k] - o)
                if k in exact_t:
                    L["exact"].append(exact_t[k] - o)
            if k in seen_t:        # engine-only delay: from the model first producing the word
                L["d_commit"].append(commit_t[k] - seen_t[k])
                if k in show_t:
                    L["d_show"].append(show_t[k] - seen_t[k])
            # stage split of the commit path
            nxt = next(((s0, t1, ms) for s0, t1, ms in starts if s0 >= o), None) if o is not None else None
            if nxt and k in seen_t:
                L["wait"].append(nxt[0] - o)
                L["infer"].append(nxt[2] / 1000)
                L["recog"].append(max(0.0, seen_t[k] - nxt[1]))
                L["agree"].append(max(0.0, commit_t[k] - max(seen_t[k], nxt[1])))
            if o is not None:
                per_word.append((k, final[k], round(o, 2), round(commit_t[k] - o, 2),
                                 round(show_t[k] - o, 2) if k in show_t else None))
    out = {f"lag_{k}": stats(v) for k, v in L.items() if k in ("letters", "commit", "show", "exact")}
    out["engine_delay_commit"], out["engine_delay_show"] = stats(L["d_commit"]), stats(L["d_show"])
    out["stages_mean"] = {k: round(statistics.mean(v), 2) for k, v in L.items()
                          if k in ("wait", "infer", "recog", "agree") and v}
    disp = [e for e in ems if e["display"]]
    out["ttfw_show"] = round(disp[0]["t"] - first_sp, 2) if disp else None
    first = next((oracle[blk.a + (0 - blk.b)] for blk in sm.get_matching_blocks()
                  if oracle is not None and blk.b <= 0 < blk.b + blk.size and oracle[blk.a - blk.b] is not None), None)
    out["first_word_lag_show"] = round(show_t[0] - first, 2) if 0 in show_t and first is not None else None
    out["_per_word"] = per_word
    return out


def pct(xs, q):
    xs = sorted(xs)
    return xs[min(len(xs) - 1, int(round(q * (len(xs) - 1))))] if xs else float("nan")


def metrics(name, audio, ems, eng, ref, vocab, oracle):
    cfg = eng.cfg
    first_sp, last_sp = speech_spans(audio)
    vocab_s = {skeleton(w) for w in vocab}
    out = dict(fixture=name, mode=cfg.mode, passes=len(ems))
    out["decode_ms_mean"] = round(statistics.mean(e["ms"] for e in ems)) if ems else 0

    # --- loops: shown display, and raw decodes
    out["loops_display"] = sum(has_loop([skeleton(w) for w in e["display"]]) for e in ems)
    out["loops_raw_decodes"] = sum(has_loop([skeleton(w) for w in split_words(e["raw"])]) for e in ems)

    # --- revisions of text already shown
    # raw/display: new display must be an extension of the old one (old may
    # scroll off the front); count emissions where it is not.
    rev_events = rev_words = 0
    prev = []
    for e in ems:
        d = [tashkeel(w) for w in e["display"]]
        if prev:
            best = 0
            for j in range(len(prev)):
                old = prev[j:]
                n = 0
                while n < len(old) and n < len(d) and old[n] == d[n]:
                    n += 1
                best = max(best, n if n == len(old) else 0)
                if n == len(old):
                    break
            else:
                lost = min(len(prev), max((sum(1 for a, b in zip(prev[j:], d) if a != b) for j in range(len(prev))), default=0))
            ok = any(prev[j:] == d[:len(prev) - j] for j in range(len(prev)))
            if not ok:
                rev_events += 1
                rev_words += min(sum(1 for a, b in zip(prev[j:], d) if a != b) + max(0, len(prev) - j - len(d))
                                 for j in range(len(prev)))
        prev = d
    if cfg.mode == "la":
        # letters only ever get added: the shown text (skeleton) must extend what was shown before
        rev_events = rev_words = 0
        prev_text = ""
        for e in ems:
            text = skeleton(" ".join(e["display"]))
            if not text.startswith(prev_text):
                rev_events += 1
                rev_words += 1
            prev_text = text
    out["display_revision_events"] = rev_events
    out["display_revision_words"] = rev_words

    # committed words: strictly append-only (checked independently of the engine)
    committed_rev = 0
    seen = []
    for e in ems:
        if cfg.mode != "la":
            break
        cm = e["display"][: e["n_committed"]]
        if cm[: len(seen)] != seen:
            committed_rev += 1
        seen = cm
    out["committed_revisions"] = committed_rev if cfg.mode == "la" else None

    # --- nothing on screen that the recognizer did not produce in that very pass (no invented / filled-in /
    # snapped text): every committed word is a word of the raw decode, every provisional word a prefix of one
    if cfg.mode == "la":
        invented = 0
        for k, e in enumerate(ems):
            raw_w = split_words(e["raw"])
            invented += sum(tashkeel(w) not in {tashkeel(x) for x in raw_w} for w in e["new"])
            # the provisional tail may be held (hysteresis) from the last few passes
            recent = [skeleton(x) for q in ems[max(0, k - 5):k + 1] for x in split_words(q["raw"])]
            invented += sum(not any(r.startswith(skeleton(w)) for r in recent) for w in e["display"][e["n_committed"]:])
        out["invented_words"] = invented

    # --- text not in the reference
    show_words = lambda e: e["display"][: e["n_committed"]] if cfg.mode == "la" else e["display"]
    oov_c = sorted({skeleton(w) for e in ems for w in show_words(e) if skeleton(w) not in vocab_s})
    out["oov_committed_words"] = oov_c
    if cfg.mode == "la":
        oov_p = sorted({skeleton(w) for e in ems for w in e["display"][e["n_committed"]:] if skeleton(w) not in vocab_s})
        out["oov_preview_words"] = oov_p
    final = ems[-1]["display"][: ems[-1]["n_committed"]] if (ems and cfg.mode == "la") else None
    if final is not None and ref is not None:
        fs = [skeleton(w) for w in final]
        rs = [skeleton(w) for w in ref]
        sm = difflib.SequenceMatcher(None, rs, fs, autojunk=False)
        extra = sum(max(0, j2 - j1) for tag, i1, i2, j1, j2 in sm.get_opcodes() if tag in ("insert", "replace"))
        missed = sum(max(0, i2 - i1) for tag, i1, i2, j1, j2 in sm.get_opcodes() if tag in ("delete", "replace"))
        matched = sum(b.size for b in sm.get_matching_blocks())
        out["extra_words"] = extra
        out["missed_words"] = missed
        out["recall"] = round(matched / len(rs), 3)
        # tashkeel exactness among matched words
        exact = tot = 0
        for b in sm.get_matching_blocks():
            for k in range(b.size):
                tot += 1
                exact += tashkeel(ref[b.a + k]) == tashkeel(final[b.b + k])
        out["tashkeel_exact"] = round(exact / tot, 3) if tot else None
        out["final_text"] = " ".join(final)

    # --- provisional tail quality: a provisional word is fine if it is (a letter prefix of)
    # the word that ends up committed at that index; flicker = shown text that was
    # later replaced by something that is not an extension of it
    if cfg.mode == "la" and ems:
        fin = ems[-1]["display"][: ems[-1]["n_committed"]]
        shown, skel_wrong, tash_wrong, seen_pv = 0, 0, 0, set()
        retract = 0
        prev_pv = []
        for e in ems:
            pv = e["display"][e["n_committed"]:]
            for j, w in enumerate(pv):
                idx = e["n_committed"] + j
                if (idx, w) in seen_pv:
                    continue
                seen_pv.add((idx, w))
                shown += 1
                if idx >= len(fin) or not skeleton(fin[idx]).startswith(skeleton(w)):
                    skel_wrong += 1
                elif skeleton(fin[idx]) == skeleton(w) and tashkeel(fin[idx]) != tashkeel(w):
                    tash_wrong += 1
            # retraction: a word position previously shown provisionally and still uncommitted now differs non-extendingly
            for j, w in enumerate(prev_pv):
                idx = e["n_committed"] - len(e["new"]) + j       # absolute index in the previous display
                if idx < e["n_committed"]:
                    continue                                     # got committed
                k = idx - e["n_committed"]
                if k >= len(pv) or not skeleton(pv[k]).startswith(skeleton(w)):
                    retract += 1
            prev_pv = pv
        out["preview_shown"], out["preview_wrong_word"], out["preview_wrong_tashkeel"] = shown, skel_wrong, tash_wrong
        out["preview_retractions"] = retract

    # --- text appearing long after the last speech (silence/tail hallucination)
    late = 0
    prev_len = 0
    for e in ems:
        cur = len(show_words(e))
        if e["t"] - e["ms"] / 1000 > last_sp + 2.0 and cur > prev_len and cfg.mode == "la":
            late += cur - prev_len
        prev_len = cur
    out["words_after_speech_end_2s"] = late
    if cfg.mode != "la":
        out["display_nonempty_after_speech_end_2s"] = sum(
            1 for e in ems if e["t"] - e["ms"] / 1000 > last_sp + 2.0 and e["display"])

    # --- steadiness / latency
    ev = [(e["t"], len(e["new"])) for e in ems if e["new"]]
    if cfg.mode == "la" and ev:
        sizes = [n for _, n in ev]
        gaps = [b[0] - a[0] for a, b in zip(ev, ev[1:])]
        out["words_per_commit_mean"] = round(statistics.mean(sizes), 2)
        out["words_per_commit_std"] = round(statistics.pstdev(sizes), 2)
        out["words_per_commit_max"] = max(sizes)
        out["commit_gap_mean"] = round(statistics.mean(gaps), 2) if gaps else None
        out["commit_gap_std"] = round(statistics.pstdev(gaps), 2) if gaps else None
        out["commit_gap_max"] = round(max(gaps), 2) if gaps else None
    disp = [e for e in ems if e["display"]]
    out["ttft_display"] = round(disp[0]["t"] - first_sp, 2) if disp else None
    cm = [e for e in ems if e["new"]]
    out["ttft_commit"] = round(cm[0]["t"] - first_sp, 2) if cm and cfg.mode == "la" else None

    if oracle is not None and ref is not None and cfg.mode == "la" and final is not None:
        out.update(word_latency(ems, final, ref, oracle, first_sp))
    return out


def run_stress(cfg: Cfg, decoder, names=None):
    """Non-recitation audio: print committed/displayed words (must be none) and
    for spliced recitations the usual accuracy metrics."""
    from .stress import cases
    ref = fixtures()["saffat"][1]
    rec = load_wav(fixtures()["saffat"][0])
    out = []
    oracle_cache = {}
    for name, (audio, expect) in cases(rec).items():
        if names and name not in names:
            continue
        eng, ems = simulate(decoder, audio, cfg)
        committed = ems[-1]["display"][: ems[-1]["n_committed"]] if (ems and cfg.mode == "la") else []
        shown = {w for e in ems for w in e["display"]}
        r = dict(case=name, passes=len(ems), committed_words=len(committed),
                 distinct_words_ever_displayed=len(shown),
                 loops_display=sum(has_loop([skeleton(w) for w in e["display"]]) for e in ems),
                 discarded={k: sum(1 for e in ems if e["skipped"] == k) for k in {e["skipped"] for e in ems if e["skipped"]}})
        if isinstance(expect, tuple):          # recitation cut mid-way: nothing past the cut may appear
            cut = expect[1]
            orc = oracle_cache.setdefault("saffat", oracle_times(decoder, rec, ref))
            allowed = sum(1 for o in orc if o is not None and o <= cut + 0.4)
            r["cut_at_s"] = cut
            r["allowed_words"] = allowed
            r["committed_words_over"] = max(0, len(committed) - allowed)
            # anything on screen past the cut must be letters of the word being recited at the cut
            over = 0
            for e in ems:
                for k, w in enumerate(e["display"]):
                    if k >= allowed and not (k < len(ref) and skeleton(ref[k]).startswith(skeleton(w))):
                        over += 1
                    elif k > allowed:
                        over += 1
            r["shown_words_over"] = over
        elif expect:
            fs = [skeleton(w) for w in committed]
            rs = [skeleton(w) for w in ref]
            sm = difflib.SequenceMatcher(None, rs, fs, autojunk=False)
            r["extra_words"] = sum(max(0, j2 - j1) for tag, i1, i2, j1, j2 in sm.get_opcodes() if tag in ("insert", "replace"))
            r["recall"] = round(sum(b.size for b in sm.get_matching_blocks()) / len(rs), 3)
            r["committed_text_tail"] = " ".join(committed[-4:])
        elif committed:
            r["committed_text"] = " ".join(committed)
        out.append(r)
        decoder.save()
    return out


PSEUDO = ROOT / "scripts/streaming/pseudo_refs.json"


def pseudo_refs():
    """Reference words for recordings with deliberate mistakes / repeats: the
    committed text of the frozen v1 engine config (verified against the
    recitation earlier). Only used to place per-word latency oracles."""
    return json.loads(PSEUDO.read_text()) if PSEUDO.exists() else {}


def run(names, cfg: Cfg, decoder, want_oracle=True):
    fx = fixtures()
    pseudo = pseudo_refs()
    results = []
    for key in names:
        wav, ref, vocab = fx[key]
        audio = load_wav(wav)
        if ref is None and key in pseudo:
            ref = pseudo[key]
        exact = fx[key][1] is not None
        orc = oracle_times(decoder, audio, ref) if (ref is not None and (want_oracle is True or (want_oracle == "exact" and exact))) else None
        decoder.save()
        eng, ems = simulate(decoder, audio, cfg)
        r = metrics(key, audio, ems, eng, ref if fx[key][1] is not None else None, vocab, None)
        if ref is not None and cfg.mode == "la" and ems:
            final = ems[-1]["display"][: ems[-1]["n_committed"]]
            r.update(word_latency(ems, final, ref, orc, speech_spans(audio)[0]))
            if exact:
                r.update(fidelity(final, ref, quran_ref(key)))
        r["_emissions"] = ems
        r["_cut_log"] = eng.cut_log
        results.append(r)
        decoder.save()
    return results


def _fmt(st):
    return "-" if not st else f"{st['mean']}/{st['p50']}/{st['p95']}"


def compact(r):
    g = r.get
    return (f"{r['fixture'][:14]:14} loops={g('loops_display')}/{g('loops_raw_decodes')} "
            f"dispRev={g('display_revision_events')} comRev={g('committed_revisions')} "
            f"oovC={len(g('oov_committed_words', []))} pv={g('preview_wrong_word')}w/{g('preview_wrong_tashkeel')}t/{g('preview_retractions')}r/{g('preview_shown')} "
            f"wer={g('wer')}/{g('wer_letters')} qfix={g('quran_fixed')} extra={g('extra_words')} miss={g('missed_words')} recall={g('recall')} tash={g('tashkeel_exact')} "
            f"late={g('words_after_speech_end_2s')} "
            f"LAG letters={_fmt(g('lag_letters'))} commit={_fmt(g('lag_commit'))} show={_fmt(g('lag_show'))} exact={_fmt(g('lag_exact'))} (mean/p50/p95) "
            f"ENGINE-DELAY commit={_fmt(g('engine_delay_commit'))} show={_fmt(g('engine_delay_show'))} "
            f"ttfw={g('ttfw_show')} firstWordLag={g('first_word_lag_show')} stages={g('stages_mean')} ms={g('decode_ms_mean')}")


def summarize(results, compact_only=False):
    if compact_only:
        for r in results:
            print(compact(r))
        return
    for r in results:
        r = {k: v for k, v in r.items() if k not in ("_emissions", "final_text")}
        for k in ("oov_committed_words", "oov_preview_words"):
            if k in r:
                r[k] = [f"{len(r[k])} words"] + [w[:14] for w in r[k][:12]]
        print(json.dumps(r, ensure_ascii=False))


def main(argv=None):
    ap = argparse.ArgumentParser()
    ap.add_argument("--fixtures", default="all")
    ap.add_argument("--cfg", default="{}", help="JSON overrides for engine.Cfg")
    ap.add_argument("--json")
    ap.add_argument("--no-oracle", action="store_true")
    ap.add_argument("--make-pseudo", action="store_true", help="freeze committed text of the default config as pseudo references")
    ap.add_argument("--compact", action="store_true")
    ap.add_argument("--stress", action="store_true", help="run the synthetic non-recitation cases instead")
    ap.add_argument("--timeline", action="store_true", help="print emissions of the first fixture")
    args = ap.parse_args(argv)
    names = list(fixtures()) if args.fixtures == "all" else args.fixtures.split(",")
    over = json.loads(args.cfg)
    dec_over = over.pop("decode", {})
    cfg = Cfg(**over, decode=dec_over)
    dec = CachedDecoder(CACHE / os.environ.get("QT_CACHE", "decodes.json"), ShimDecoder)
    if args.make_pseudo:
        out = {}
        for key, (wav, ref, vocab) in fixtures().items():
            if ref is None:
                eng, _ = simulate(dec, load_wav(wav), Cfg())
                out[key] = list(eng.committed)
        PSEUDO.write_text(json.dumps(out, ensure_ascii=False, indent=1))
        print("wrote", PSEUDO)
        dec.close()
        return
    if args.stress:
        for r in run_stress(cfg, dec):
            print(json.dumps(r, ensure_ascii=False))
        dec.close()
        return
    res = run(names, cfg, dec, not args.no_oracle)
    summarize(res, args.compact)
    if args.timeline:
        for e in res[0]["_emissions"]:
            print(f"{e['t']:6.2f} +{e['ms']:4d}ms new={' '.join(e['new'])!r:40} | {' '.join(e['display'])}")
    if args.json:
        Path(args.json).write_text(json.dumps([{k: v for k, v in r.items() if k != '_emissions'} for r in res],
                                              ensure_ascii=False, indent=1))
    dec.close()


if __name__ == "__main__":
    main()
