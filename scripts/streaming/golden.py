"""Export the decodes the default engine config touches on every fixture and
stress case into scripts/tests/data/decodes.json.gz, so tests replay the
real-model behaviour without a model.

    python3 -m scripts.streaming.golden        # (re)generate; needs the model
"""
import gzip
import json

from .decoder import CACHE, CachedDecoder, ShimDecoder, ROOT
from .engine import Cfg
from .eval import fixtures, run, run_stress

OUT = ROOT / "scripts/tests/data/decodes.json.gz"
STRESS = [f"cut-{t}s" for t in (6.3, 8.9, 11.2, 13.4, 15.6, 17.7, 19.5, 21.6, 24.3, 26.8)] + ["silence", "noise-0.01", "noise-0.03", "noise-0.08", "hum", "clicks",
          "pause-8s", "noise-then-recitation", "recitation-then-noise"]


def main():
    dec = CachedDecoder(CACHE / "decodes.json", ShimDecoder)
    cfg = Cfg()
    run(list(fixtures()), cfg, dec, want_oracle="exact")   # oracle decodes (latency reference) for exactly-known recitations
    run_stress(cfg, dec, STRESS)
    out = {}
    for k in dec.used:
        v = dict(dec.store[k])
        v["tokens"] = [[t, round(p, 4)] for t, p in (v.get("tokens") or [])]
        v["min_p"] = round(v["min_p"], 4)
        out[k] = v
    OUT.parent.mkdir(parents=True, exist_ok=True)
    with gzip.open(OUT, "wt", compresslevel=9) as f:
        json.dump(out, f)
    print(f"{len(out)} decodes -> {OUT} ({OUT.stat().st_size // 1024} KB)")
    dec.close()


if __name__ == "__main__":
    main()
