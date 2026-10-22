"""Fixtures with deliberate recitation mistakes, spliced from the As-Saffat 1-7 clip
(plus one TTS word for the wrong-harakah case). The *spoken* transcript is known by
construction; the *quran* text is what a correcting engine would wrongly output.

    python3 -m scripts.streaming.mistakes          # build wavs + spec json (needs the model for word times)

Output: QuranTests/Fixtures/audio/mistakes/<name>.wav and mistakes.json
(name -> {spoken: [...], quran: [...]}). Both are committed, so tests need no model.
"""
import json
import subprocess
import wave

import numpy as np

from .decoder import CACHE, ROOT, SR, CachedDecoder, ShimDecoder
from .eval import ayah_words, load_wav, oracle_times, fixtures
from .text import skeleton, split_words

OUT = ROOT / "QuranTests/Fixtures/audio/mistakes"
SPEC = OUT / "mistakes.json"
XF = int(0.01 * SR)


def valleys(audio):
    """Times (s) of local energy minima: candidate word boundaries."""
    fr, hop = 320, 160
    env = np.array([np.sqrt((audio[i:i + fr] ** 2).mean()) for i in range(0, len(audio) - fr, hop)])
    sm = np.convolve(env, np.ones(3) / 3, "same")
    out = []
    for k in range(5, len(sm) - 5):
        if sm[k] == sm[k - 3:k + 4].min() and sm[k] < 0.85 * sm[max(0, k - 20):k + 20].max():
            out.append(k * 0.01)
    return out


def join(parts):
    parts = [p for p in parts if len(p)]
    out = parts[0].copy()
    for p in parts[1:]:
        n = min(XF, len(out), len(p))
        ramp = np.linspace(0, 1, n, dtype=np.float32)
        out[-n:] = out[-n:] * (1 - ramp) + p[:n] * ramp
        out = np.concatenate([out, p[n:]])
    return out


def reads_as(dec, audio, expected):
    """A clean decode of the last 12 s of `audio` contains `expected` (skeletons) as a contiguous run."""
    from .engine import Cfg
    hyp = [skeleton(x) for x in split_words(dec.decode(pad(audio, 12), Cfg().decode_params("")).text)]
    e = [skeleton(x) for x in expected]
    return any(hyp[i:i + len(e)] == e for i in range(len(hyp) - len(e) + 1))


def splice(audio, plan, S):
    """plan: list of (start, end) boundary keys or ndarray; S: boundary key -> sample index."""
    return join([p if isinstance(p, np.ndarray) else audio[S[p[0]]:S[p[1]]] for p in plan])


def tts_word(text, name):
    CACHE.mkdir(exist_ok=True)
    aiff, wav = CACHE / f"{name}.aiff", CACHE / f"{name}.wav"
    subprocess.run(["say", "-v", "Majed", "-r", "110", "-o", str(aiff), text], check=True)
    subprocess.run(["afconvert", "-f", "WAVE", "-d", "LEI16@16000", "-c", "1", str(aiff), str(wav)], check=True)
    w = wave.open(str(wav))
    a = np.frombuffer(w.readframes(w.getnframes()), dtype=np.int16).astype(np.float32) / 32768
    idx = np.nonzero(np.abs(a) > 0.01)[0]
    return a[idx[0]:idx[-1] + 1]


def pad(x, n):
    x = x[-n * SR:]
    return np.concatenate([np.zeros(n * SR - len(x), dtype=np.float32), x])


def cands(vs, t):
    """Valleys that can end the word first recognisable at time t (it is recognisable before it ends)."""
    return [int(v * SR) for v in vs if t - 0.5 <= v <= t + 1.2]


def find_junction(dec, label, left_src, lcs, mid, right_src, rcs, expect, follow=2.5, fwd=False, min_r=0):
    """Choose a cut in `left_src` (from lcs) and a cut in `right_src` (from rcs) so a clean decode of
    left[:l] + mid + right[r:r+follow] contains `expect` as a contiguous run - the cuts are accepted
    only if the recognizer reads exactly the intended words across the splice."""
    from .engine import Cfg
    prm = Cfg().decode_params("")
    e = [skeleton(x) for x in expect]
    for l in lcs:
        for r in rcs:
            if r < min_r or (fwd and r < l + int(0.15 * SR)):
                continue
            parts = [left_src[:l]] + ([mid] if mid is not None else []) + [right_src[r:r + int(follow * SR)]]
            hyp = [skeleton(x) for x in split_words(dec.decode(pad(join(parts), 12), prm).text)]
            if any(hyp[i:i + len(e)] == e for i in range(len(hyp) - len(e) + 1)):
                return l, r
    print("  NO verified junction:", label, hyp)
    return None


def build(dec):
    name, ref, _ = fixtures()["saffat"]
    X = load_wav(name)
    ends = oracle_times(dec, X, ref)
    vs = valleys(X)
    C = lambda i: cands(vs, ends[i])
    cases = {}

    # skipped word 13: ...وَمَا | وَرَبُّ...
    j = find_junction(dec, "skip", X, C(12), None, X, C(13), [ref[11], ref[12], ref[14]], fwd=True)
    if j:
        cases["skip-word"] = (join([X[:j[0]], X[j[1]:]]), ref[:13] + ref[14:])
    # substituted word: some word t replaced by the audio of word s (first pair the recognizer reads as spliced)
    for t, sw in ((21, 15), (18, 21), (19, 15), (22, 15), (22, 10), (16, 15), (17, 21), (23, 15), (20, 15), (14, 10), (12, 21), (25, 21)):
        j1 = find_junction(dec, f"swap-in {t}<-{sw}", X, C(t - 1), None, X, C(sw - 1), [ref[t - 1], ref[sw]], 1.6)
        if not j1:
            continue
        for l2 in [c for c in C(sw) if c > j1[1] + int(0.3 * SR)]:
            ctx = join([X[:j1[0]], X[j1[1]:l2]])
            j2 = find_junction(dec, f"swap-out {t}<-{sw}", ctx, [len(ctx)], None, X, C(t), [ref[sw], ref[t + 1]])
            if j2:
                x, sp = join([ctx, X[j2[1]:]]), ref[:t] + [ref[sw]] + ref[t + 1:]
                if not reads_as(dec, x, sp[-3:]):      # the end of the clip must stay readable too
                    continue
                cases["swap-word"] = (x, sp)
                print("swap fixture: word", t, "replaced by word", sw)
                break
        if "swap-word" in cases:
            break
    # a phrase recited twice (the model collapses an immediately repeated *single* word even in a clean
    # decode, so the repeat fixture repeats the two words إِلَٰهَكُمْ لَوَاحِدٌ, 7-8)
    from .engine import Cfg
    gap = np.random.default_rng(0).normal(0, 0.003, int(0.4 * SR)).astype(np.float32)   # a breath between the two recitations
    e = [skeleton(w) for w in ref[7:9]] * 2
    for l in C(8):
        for r in C(6):
            if l - r < int(0.3 * SR):
                continue
            x = join([X[:l], gap, X[r:l], X[l:]])
            k = x[:len(X[:l]) + len(gap) + (l - r) + int(2 * SR)]
            hyp = [skeleton(w) for w in split_words(dec.decode(pad(k, 12), Cfg().decode_params("")).text)]
            if any(hyp[i:i + 4] == e for i in range(len(hyp) - 3)):
                cases["repeat-phrase"] = (x, ref[:9] + ref[7:9] + ref[9:])
                break
        if "repeat-phrase" in cases:
            break
    # wrong harakah: كُلِّ (24) recited كُلَّ (TTS)
    wrong = "كُلَّ"
    tts = tts_word(wrong, "tts_kulla")
    j1 = find_junction(dec, "harakah-in", X, C(23), tts, X, [0], [ref[22], ref[23], wrong], 0.01)
    if j1:
        j2 = find_junction(dec, "harakah-out", join([X[:j1[0]], tts]), [len(join([X[:j1[0]], tts]))], None, X, C(24), [wrong, ref[25]], min_r=j1[0] + int(0.15 * SR))
        if j2:
            cases["wrong-harakah"] = (join([X[:j1[0]], tts, X[j2[1]:]]), ref[:24] + [wrong] + ref[25:])
    OUT.mkdir(parents=True, exist_ok=True)
    spec = {}
    for label, (a, spoken) in cases.items():
        a = np.clip(a, -1, 1)
        with wave.open(str(OUT / f"{label}.wav"), "wb") as w:
            w.setnchannels(1), w.setsampwidth(2), w.setframerate(SR)
            w.writeframes((a * 32767).astype(np.int16).tobytes())
        spec[label] = dict(spoken=spoken, quran=ref, seconds=round(len(a) / SR, 1))
    SPEC.write_text(json.dumps(spec, ensure_ascii=False, indent=1))
    return spec


def load_spec():
    return json.loads(SPEC.read_text()) if SPEC.exists() else {}


def load_mistake_wav(label):
    w = wave.open(str(OUT / f"{label}.wav"))
    return np.frombuffer(w.readframes(w.getnframes()), dtype=np.int16).astype(np.float32) / 32768


if __name__ == "__main__":
    dec = CachedDecoder(CACHE / "decodes.json", ShimDecoder)
    spec = build(dec)
    dec.close()
    print({k: (v["seconds"], len(v["spoken"])) for k, v in spec.items()})
