"""A/B audio enhancement through the streaming engine. WER/tashkeel vs spoken reference on exact fixtures.

    python3 -m scripts.streaming.enh_ab [--fixtures=saffat,sajda-correct] ['{"floor_db":-10}' ...]
Conditions: clean / noisy / reverb / quiet+noisy, each raw vs enhanced.
"""
import difflib
import json
import sys
from dataclasses import replace

from .decoder import CACHE, CachedDecoder, ShimDecoder
from .engine import Cfg
from .enhance import Enh, degrade, enhance, nn_denoise
from .eval import fixtures, load_wav, simulate
from .text import skeleton, tashkeel

CONDS = {
    "clean": {},
    "noisy10": dict(snr_db=10),
    "reverb": dict(rt60=0.6),
    "quiet+noise": dict(snr_db=15, gain_db=-24),
}


def score(ems, ref):
    final = ems[-1]["display"][: ems[-1]["n_committed"]] if ems else []
    rs, fs = [skeleton(w) for w in ref], [skeleton(w) for w in final]
    sm = difflib.SequenceMatcher(None, rs, fs, autojunk=False)
    hit = sum(b.size for b in sm.get_matching_blocks())
    wer = 1 - hit / len(rs)
    rt, ft = [tashkeel(w) for w in ref], [tashkeel(w) for w in final]
    th = sum(b.size for b in difflib.SequenceMatcher(None, rt, ft, autojunk=False).get_matching_blocks())
    return round(wer, 3), round(1 - th / len(rt), 3), len(final), len(ref)


def main():
    args = [a for a in sys.argv[1:] if not a.startswith("--")]
    only = next((a.split("=", 1)[1].split(",") for a in sys.argv[1:] if a.startswith("--fixtures=")), ["saffat", "sajda-correct"])
    variants = [("raw", None)] + [(a, a if a.startswith("nn:") else Enh(**json.loads(a))) for a in (args or ["{}"])]
    dec = CachedDecoder(CACHE / "decodes_enh.json", ShimDecoder)
    fx = fixtures()
    for key in only:
        wav, ref, _ = fx[key]
        base = load_wav(wav)
        for cname, kw in CONDS.items():
            deg = degrade(base, **kw) if kw else base
            for vname, cfg in variants:
                audio = deg if cfg is None else nn_denoise(deg, cfg[3:]) if isinstance(cfg, str) else enhance(deg, cfg)
                _, ems = simulate(dec, audio, Cfg())
                w, t, n, m = score(ems, ref)
                print(f"{key:14} {cname:12} {vname[:50]:50} wer={w} tashkeelErr={t} words={n}/{m}", flush=True)
                dec.save()
    dec.close()


if __name__ == "__main__":
    main()
