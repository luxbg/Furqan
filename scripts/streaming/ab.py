"""A/B a list of engine configs over every fixture with a known spoken transcript (exact
recitations + mistake fixtures) plus the user recordings. One table row per config and fixture.

    python3 -m scripts.streaming.ab '{}' '{"prov_hyst":3}' ...      (--diff prints output vs spoken)
"""
import difflib
import json
import sys

from .decoder import CACHE, CachedDecoder, ShimDecoder
from .engine import Cfg
from .eval import fixtures, run
from .text import tashkeel


def row(r):
    g = r.get
    f = lambda s: "-" if not s else f"{s['mean']:.2f}/{s['p50']:.2f}/{s['p95']:.2f}"
    return (f"{r['fixture'][:15]:15} wer={g('wer')} qfix={g('quran_fixed')} invented={g('invented_words')} loops={g('loops_display')} comRev={g('committed_revisions')} "
            f"dispRev={g('display_revision_events')} late={g('words_after_speech_end_2s')} pvWrong={g('preview_wrong_word')}/{g('preview_retractions')} "
            f"commit={f(g('lag_commit'))} show={f(g('lag_show'))} letters={f(g('lag_letters'))} ttfw={g('ttfw_show')} first={g('first_word_lag_show')}")


def main():
    args = [a for a in sys.argv[1:] if not a.startswith("--")]
    only = next((a.split("=", 1)[1].split(",") for a in sys.argv[1:] if a.startswith("--fixtures=")), None)
    diff = "--diff" in sys.argv
    dec = CachedDecoder(CACHE / "decodes.json", ShimDecoder)
    fx = fixtures()
    for c in args:
        over = json.loads(c)
        d = over.pop("decode", {})
        print("##", c, flush=True)
        for r in run(only or list(fx), Cfg(**over, decode=d), dec, want_oracle=True):
            print(row(r), flush=True)
            if diff and fx[r["fixture"]][1] is not None and r["fixture"] in fx and r.get("final_text") is not None:
                ref = [tashkeel(w) for w in fx[r["fixture"]][1]]
                out = [tashkeel(w) for w in r["final_text"].split()]
                for op, i1, i2, j1, j2 in difflib.SequenceMatcher(None, ref, out, autojunk=False).get_opcodes():
                    if op != "equal":
                        print("     ", op, "spoken:", " ".join(ref[i1:i2]), "| out:", " ".join(out[j1:j2]))
        dec.save()
    dec.close()


if __name__ == "__main__":
    main()
