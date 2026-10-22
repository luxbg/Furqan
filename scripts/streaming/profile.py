"""Where does one inference pass spend its time?  python3 -m scripts.streaming.profile"""
import statistics
import sys

import numpy as np

from .decoder import SR, ShimDecoder
from .eval import fixtures, load_wav


def med(dec, win, params, n=7):
    dec.decode(win, params)                      # warm
    ms = [dec.decode(win, params).ms for _ in range(n)]
    return statistics.median(ms)


def main():
    dec = ShimDecoder()
    a = load_wav(fixtures()["saffat"][0])
    win = a[int(8 * SR):int(16 * SR)]            # 8 s of continuous recitation
    base = dict(ctx_margin=64, ctx_rounding=64, n_threads=4)
    full = med(dec, win, base)
    enc = med(dec, win, {**base, "max_tokens": 1})
    tokens = len(dec.decode(win, base).tokens)
    print(f"8s window: full pass {full:.0f} ms | encoder+1 token {enc:.0f} ms | decoder {full-enc:.0f} ms for {tokens} tokens")
    for label, p in [("margin 64 round 64 (ctx 512)", {}),
                     ("margin 16 round 16 (ctx 416)", dict(ctx_margin=16, ctx_rounding=16)),
                     ("margin 0  round 8  (ctx 400)", dict(ctx_margin=0, ctx_rounding=8)),
                     ("threads 2", dict(n_threads=2)), ("threads 6", dict(n_threads=6)),
                     ("threads 8", dict(n_threads=8))]:
        q = {**base, **p}
        print(f"{label:32} full {med(dec, win, q):.0f} ms | enc {med(dec, win, {**q, 'max_tokens': 1}):.0f} ms")
    for secs in (4, 5, 6, 7, 8):
        w = np.concatenate([np.zeros(int((8 - secs) * SR), dtype=np.float32), a[int(8 * SR):int((8 + secs) * SR)]])
        print(f"{secs}s audio padded to 8s: {med(dec, w, base):.0f} ms | unpadded ctx {med(dec, a[int(8*SR):int((8+secs)*SR)], base):.0f} ms")
    dec.close()


if __name__ == "__main__":
    main()
