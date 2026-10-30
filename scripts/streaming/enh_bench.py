"""Benchmark enhancement variants through the streaming engine over all exact-reference fixtures x degradations.
Prints mean WER per condition and overall (lower = better). Decodes are cached, so reruns are cheap.

    python3 -m scripts.streaming.enh_bench raw '{"static_gain":true,"denoise":false,"dereverb":false,"tilt_db":0}' nn:dpdfnet4 ...
"""
import json
import sys

import numpy as np

from .decoder import CACHE, CachedDecoder, ShimDecoder
from .engine import Cfg
from .enh_ab import score
from .enhance import Enh, degrade, enhance, nn_denoise
from .eval import fixtures, load_wav, simulate

FIX = ["saffat", "sajda-correct", "m-wrong-harakah"]
CONDS = {
    "clean": {},
    "quiet": dict(gain_db=-24),
    "noise10": dict(snr_db=10),
    "noise5": dict(snr_db=5, seed=1),
    "reverb.8": dict(rt60=0.8),
    "rev+noise": dict(rt60=0.5, snr_db=15, seed=2),
    "farmic": dict(rt60=0.4, snr_db=15, gain_db=-18, seed=3),
}


def apply(v, audio):
    if v == "raw":
        return audio
    if v.startswith("nn:"):
        return nn_denoise(audio, v[3:])
    return enhance(audio, Enh(**json.loads(v)))


def main():
    variants = [a for a in sys.argv[1:] if not a.startswith("--")]
    conds = next((a.split("=", 1)[1].split(",") for a in sys.argv[1:] if a.startswith("--conds=")), list(CONDS))
    fx = fixtures()
    dec = CachedDecoder(CACHE / "decodes_enh.json", ShimDecoder)
    base = {k: load_wav(fx[k][0]) for k in FIX}
    for v in variants:
        res = {}
        for c in conds:
            w = []
            for k in FIX:
                a = apply(v, degrade(base[k], **CONDS[c]) if CONDS[c] else base[k])
                _, ems = simulate(dec, a, Cfg())
                w.append(score(ems, fx[k][1])[0])
                dec.save()
            res[c] = round(float(np.mean(w)), 3)
        print(f"{v[:70]:70} ALL={np.mean(list(res.values())):.3f} " + " ".join(f"{c}={x}" for c, x in res.items()), flush=True)
    dec.close()


if __name__ == "__main__":
    main()
