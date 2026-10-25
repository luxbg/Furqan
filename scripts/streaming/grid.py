"""Run several engine configs over fixtures; one compact line each.
    python3 -m scripts.streaming.grid saffat '{"agree":2}' '{"agree":3}' ..."""
import json
import os
import sys

from .decoder import CACHE, CachedDecoder, ShimDecoder
from .engine import Cfg
from .eval import compact, fixtures, run

names = sys.argv[1].split(",") if sys.argv[1] != "all" else list(fixtures())
dec = CachedDecoder(CACHE / os.environ.get("QT_CACHE", "decodes.json"), ShimDecoder)
for c in sys.argv[2:]:
    over = json.loads(c)
    d = over.pop("decode", {})
    print("##", c)
    for r in run(names, Cfg(**over, decode=d), dec, want_oracle=True):
        print(compact(r), flush=True)
dec.close()
