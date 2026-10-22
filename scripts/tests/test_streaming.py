"""Streaming transcription engine: the text shown is what the recognizer heard (never what the
Quran says should be there), no loops, no hallucinated text, committed words never rewritten.

Two layers:
  * scripted-decoder unit tests (synthetic audio + hand-written passes)
  * golden replay: real-model decodes recorded on the fixtures (see
    scripts/streaming/golden.py) replayed through the same real-time
    harness the metrics come from - no model needed.

    python3 -m pytest scripts/tests
"""
import difflib
import shutil

import numpy as np
import pytest

from scripts.streaming.decoder import SR, Decode, GoldenDecoder
from scripts.streaming.engine import Cfg, StreamingEngine
from scripts.streaming.eval import (AUDIO, ROOT, fidelity, fixtures, load_wav, metrics, quran_ref, run, run_stress, simulate,
                                    speech_spans)
from scripts.streaming.stress import cases
from scripts.streaming.text import has_loop, skeleton, tashkeel

GOLDEN = ROOT / "scripts/tests/data/decodes.json.gz"


# ---------------------------------------------------------------- helpers
def voiced(seconds: float, amp: float = 0.1) -> np.ndarray:
    """Synthetic vowel-like audio in 0.5 s bursts with 0.2 s gaps (a perfectly
    steady tone has no noise floor to stand out from): passes the energy +
    voicing gate."""
    t = np.arange(int(seconds * SR)) / SR
    on = (t % 0.7) < 0.5
    tone = sum(np.sin(2 * np.pi * 120 * k * t) / k for k in range(1, 6))
    noise = np.random.default_rng(0).normal(0, 0.001, len(t))
    return (np.where(on, amp * tone, noise)).astype(np.float32)


def words_decode(text: str, p: float = 0.99, ms: int = 300) -> Decode:
    toks = []
    for w in text.split():
        toks += [(" " + w[0], p), (w[1:], p)]
    return Decode(text, p, ms, toks)


class Scripted:
    """Returns pass i of `passes` (the last one repeats)."""

    def __init__(self, passes):
        self.passes, self.calls = passes, 0

    def decode(self, samples, params):
        d = self.passes[min(self.calls, len(self.passes) - 1)]
        self.calls += 1
        return d(samples) if callable(d) else d


def drive(engine, audio, step_s=0.3):
    """Feed audio like a mic: poll every step; returns committed snapshots."""
    snaps = []
    pos = int(0.5 * SR)
    while pos <= len(audio):
        engine.poll(audio[:pos][-30 * SR:], pos)
        snaps.append(list(engine.committed))
        pos += int(step_s * SR)
    return snaps


def assert_append_only(snaps):
    for a, b in zip(snaps, snaps[1:]):
        assert b[:len(a)] == a, f"committed text was rewritten: {a} -> {b}"


# ---------------------------------------------------------------- unit tests
def test_silence_never_decodes():
    dec = Scripted([words_decode("وَالصَّافَّاتِ صَفًّا")])
    eng = StreamingEngine(dec)
    drive(eng, np.zeros(10 * SR, dtype=np.float32))
    assert dec.calls == 0 and eng.committed == []


def test_noise_and_clicks_never_decode():
    rng = np.random.default_rng(0)
    for audio in (rng.normal(0, 0.05, 10 * SR).astype(np.float32),
                  np.where(np.arange(10 * SR) % (SR // 2) == 0, 0.8, 0.0).astype(np.float32)):
        dec = Scripted([words_decode("تَنْفَرُّ")])
        eng = StreamingEngine(dec)
        drive(eng, audio)
        assert dec.calls == 0 and eng.committed == []


def test_looping_pass_never_commits():
    loop = "السَّمَاوَاتِ " * 12
    dec = Scripted([words_decode(loop)])
    eng = StreamingEngine(dec)
    snaps = drive(eng, voiced(6))
    assert dec.calls > 3 and snaps[-1] == []


def test_non_arabic_pass_never_commits():
    for text in ("The quick brown fox jumps over the lazy dog", "U. - U. - U. - U. - U. - U."):
        dec = Scripted([words_decode(text)])
        eng = StreamingEngine(dec)
        assert drive(eng, voiced(6))[-1] == []


def test_degenerate_word_blocks_but_does_not_poison_good_words():
    good = "وَالصَّافَّاتِ صَفًّا فَالزَّاجِرَاتِ زَجْرًا فَالتَّالِيَاتِ"
    bad = "إِنَّ زَدْنَ" + "ن" * 40
    dec = Scripted([words_decode(good + " " + bad)])
    eng = StreamingEngine(dec)
    snaps = drive(eng, voiced(6))
    assert "".join(snaps[-1]).count("ن" * 6) == 0
    assert snaps[-1][:4] == good.split()[:4]


def test_low_probability_words_never_commit():
    # whisper's classic hallucination on near-silence: low token prob, stable text
    dec = Scripted([words_decode("ترجمة نانسي قنقر", p=0.2)])
    eng = StreamingEngine(dec)
    assert drive(eng, voiced(6))[-1] == []


def test_hallucination_in_trailing_silence_is_not_flushed():
    speech = voiced(4)
    audio = np.concatenate([speech, np.zeros(6 * SR, dtype=np.float32)])
    real = words_decode("وَالصَّافَّاتِ صَفًّا فَالزَّاجِرَاتِ")
    junk = words_decode("تَنْفَرُّ", p=0.17)
    dec = Scripted([lambda s: real if np.abs(s[-SR:]).max() > 0.01 else junk])
    eng = StreamingEngine(dec)
    snaps = drive(eng, audio)
    assert "تَنْفَرُّ" not in snaps[-1]
    assert_append_only(snaps)


def test_committed_never_rewritten_when_hypotheses_flicker():
    passes = [words_decode(t) for t in (
        "وَصَرَهُمْا",
        "وَالصَّالِّ",
        "وَالصَّافَّاتِ صَافَّاتِ",
        "وَالصَّافَّاتِ صَفًّا",
        "وَالصَّافَّاتِ صَفَّةٍ فَالزَّاجِرَ",
        "وَالصَّافَّاتِ صَفًّا فَالزَّاجِرَاتِ زَجْرَاتِ",
        "وَالصَّافَّاتِ صَفًّا فَالزَّاجِرَاتِ زَجْرًا",
        "وَالصَّافَّاتِ صَفًّا فَالزَّاجِرَاتِ زَجْرًا فَالتَّجْرَاتِ",
        "صَفًّا فَالزَّاجِرَاتِ زَجْرًا فَالتَّالِيَاتِ ذِكْرًا",
        "فَالزَّاجِرَاتِ زَجْرًا فَالتَّالِيَاتِ ذِكْرًا إِنَّ",
    )]
    eng = StreamingEngine(Scripted(passes))
    snaps = drive(eng, voiced(9), step_s=0.35)
    assert_append_only(snaps)
    for w in snaps[-1]:
        assert w not in ("وَصَرَهُمْا", "وَالصَّالِّ", "صَافَّاتِ", "صَفَّةٍ", "زَجْرَاتِ")


def test_last_word_is_held_until_another_follows():
    # a lone (possibly truncated) trailing word must not commit on its own
    dec = Scripted([words_decode("وَالصَّافَّاتِ صَفًّا فَالزَّا", p=0.6)])
    eng = StreamingEngine(dec)
    assert "فَالزَّا" not in drive(eng, voiced(6))[-1]


def test_stream_recovers_when_a_committed_word_is_contradicted():
    """A later pass disagreeing with an already-committed word must not stall
    new words (committed text stays, the stream just continues)."""
    seq = ["وَالصَّافَّاتِ صَفًّا فَالزَّاجِرَاتِ زَجْرَاتِ زَجْرًا"] * 3 + \
          ["وَالصَّافَّاتِ صَفًّا فَالزَّاجِرَاتِ زَجْرًا فَالتَّالِيَاتِ ذِكْرًا إِنَّ"] * 6
    eng = StreamingEngine(Scripted([words_decode(t) for t in seq]))
    snaps = drive(eng, voiced(10), step_s=0.35)
    assert_append_only(snaps)
    assert "فَالتَّالِيَاتِ" in snaps[-1]


# ---------------------------------------------------------------- golden replay
needs_golden = pytest.mark.skipif(not GOLDEN.exists(), reason="golden decodes missing")


@pytest.fixture(scope="module")
def golden():
    return GoldenDecoder(GOLDEN)


def _audio_or_skip(name):
    try:
        return load_wav(name)
    except (StopIteration, FileNotFoundError, OSError):
        pytest.skip("fixture audio / afconvert unavailable")


# Word error rate against what was SPOKEN, measured on the golden decodes. Every As-Saffat based clip carries the same
# model-level error in its first words (صَفًّا is heard as صَفَّاتِ in the padded cold-start window); the swap clip's last
# word is heard with a different ending.
MAX_WER = {"saffat": 0.04, "sajda-correct": 0.0, "m-skip-word": 0.04, "m-swap-word": 0.12, "m-repeat-phrase": 0.04,
           "m-wrong-harakah": 0.12}
SPOKEN_CLIPS = [k for k, v in fixtures().items() if v[1] is not None]


@needs_golden
@pytest.mark.parametrize("key", list(fixtures()))
def test_golden_fixture_has_no_loops_no_revisions_no_hallucination(golden, key):
    wav, ref, vocab = fixtures()[key]
    audio = _audio_or_skip(wav)
    eng, ems = simulate(golden, audio, Cfg())
    m = metrics(key, audio, ems, eng, ref, vocab, None)
    assert m["loops_display"] == 0
    assert m["committed_revisions"] == 0
    assert m["invented_words"] == 0          # every word on screen was produced by the recognizer in a recent pass
    slack = 0 if ref is not None else 2      # recordings with backtracking: the provisional tail legitimately changes
    assert m["display_revision_events"] <= slack
    assert m["words_after_speech_end_2s"] == 0
    # committed words never contain degenerate / non-Arabic text
    assert all(all(0x0600 <= ord(c) <= 0x06FF or c in ".،" for c in w) for w in eng.committed)
    # a repeated phrase in the recitation (backtracking, or a mistake clip) may repeat; nothing else may loop
    assert not has_loop([skeleton(w) for w in eng.committed])
    if ref is not None:
        out = ems[-1]["display"][: ems[-1]["n_committed"]]
        assert fidelity(out, ref, quran_ref(key))["wer"] <= MAX_WER[key], key
    # nothing committed past the last spoken word's decode
    first, last = speech_spans(audio)
    assert ems[-1]["t"] - ems[-1]["ms"] / 1000 < last + 6


@needs_golden
def test_golden_correct_recitation_is_transcribed_exactly(golden):
    wav, ref, _ = fixtures()["sajda-correct"]
    eng, _ = simulate(golden, _audio_or_skip(wav), Cfg())
    assert [tashkeel(w) for w in eng.committed] == [tashkeel(w) for w in ref]


def _final(key, golden):
    wav, ref, _ = fixtures()[key]
    eng, ems = simulate(golden, _audio_or_skip(wav), Cfg())
    return eng.committed, ems


@needs_golden
def test_golden_a_skipped_word_stays_skipped(golden):
    out, _ = _final("m-skip-word", golden)
    sk = [skeleton(w) for w in out]
    assert skeleton("بَيْنَهُمَا") not in sk           # the Quran has it between وَمَا and وَرَبُّ; the reciter did not say it
    i = sk.index(skeleton("وَمَا"))
    assert sk[i + 1] == skeleton("وَرَبُّ")           # the two neighbours stay adjacent


@needs_golden
def test_golden_a_swapped_word_is_shown_as_recited(golden):
    out, _ = _final("m-swap-word", golden)
    sk = [skeleton(w) for w in out]
    assert sk[12] == skeleton("الْكَوَاكِبِ")           # spoken in place of وَمَا
    assert skeleton("وَمَا") not in sk                 # and وَمَا was not put back


@needs_golden
def test_golden_a_phrase_recited_twice_is_shown_twice(golden):
    out, _ = _final("m-repeat-phrase", golden)
    sk = [skeleton(w) for w in out]
    assert sk.count(skeleton("لَوَاحِدٌ")) == 2 and sk.count(skeleton("إِلَٰهَكُمْ")) == 2


@needs_golden
def test_golden_the_pipeline_never_corrects_toward_the_quran(golden):
    """Words fixed toward the Quran: none, except what the acoustic model itself reads. The wrong-harakah clip carries
    the one such word (the model reads the synthetic كُلَّ before شَيْطَانٍ as the Quranic كُلِّ in every window): the engine
    never produces text of its own (invented_words == 0 above), so this is the model's bias and is bounded here."""
    for key in SPOKEN_CLIPS:
        out, _ = _final(key, golden)
        f = fidelity(out, fixtures()[key][1], quran_ref(key))
        assert f["quran_fixed"] == (1 if key == "m-wrong-harakah" else 0), (key, f)


@needs_golden
def test_golden_as_saffat_streams_in_small_steady_steps(golden):
    wav, ref, vocab = fixtures()["saffat"]
    audio = _audio_or_skip(wav)
    eng, ems = simulate(golden, audio, Cfg())
    m = metrics("saffat", audio, ems, eng, ref, vocab, None)
    assert m["words_per_commit_max"] <= 2
    assert m["commit_gap_max"] <= 3.0
    assert m["preview_wrong_word"] == 0 and m["preview_retractions"] == 0


@needs_golden
def test_golden_stress_non_speech_emits_nothing(golden):
    rec = _audio_or_skip(fixtures()["saffat"][0])
    res = {r["case"]: r for r in run_stress(Cfg(), golden, [
        "silence", "noise-0.01", "noise-0.03", "noise-0.08", "hum", "clicks"])}
    for name, r in res.items():
        assert r["committed_words"] == 0 and r["distinct_words_ever_displayed"] == 0, name


@needs_golden
def test_golden_stress_noise_around_recitation_adds_no_text(golden):
    _audio_or_skip(fixtures()["saffat"][0])
    res = {r["case"]: r for r in run_stress(Cfg(), golden, ["pause-8s", "noise-then-recitation", "recitation-then-noise"])}
    for name, r in res.items():
        assert r["extra_words"] <= 1, name          # the one model-level error in the first words
        assert r["recall"] >= 0.93, name
        assert r["loops_display"] == 0, name


# ---------------------------------------------------------------- speed: expected-word fast path + provisional tail
SAFFAT = "وَالصَّافَّاتِ صَفًّا فَالزَّاجِرَاتِ زَجْرًا فَالتَّالِيَاتِ ذِكْرًا إِنَّ إِلَهَكُمْ لَوَاحِدٌ"


def per_pass(passes, cfg, spacing_s=0.4, start_s=3.0):
    """Committed words after each scripted pass (one poll = one pass)."""
    eng = StreamingEngine(Scripted([words_decode(t) for t in passes]), cfg)
    audio = voiced(start_s + spacing_s * len(passes) + 0.5)
    out = []
    for i in range(len(passes)):
        pos = int((start_s + spacing_s * i) * SR)
        eng.poll(audio[:pos], pos)
        out.append(list(eng.committed))
    return out, eng


def test_wrong_words_are_committed_exactly_as_heard_and_as_fast_as_right_ones():
    right = SAFFAT.split()
    wrong = right[:5] + ["كُتُبًا"] + right[6:]            # a word that is not in the Quran at that place (or at all)
    a, _ = per_pass([" ".join(right[:7])] * 5, Cfg())
    b, _ = per_pass([" ".join(wrong[:7])] * 5, Cfg())
    assert [len(x) for x in a] == [len(x) for x in b]    # same speed at every pass
    assert b[-1] == wrong[:len(b[-1])] and "كُتُبًا" in b[-1] and "ذِكْرًا" not in b[-1]


def test_a_word_that_was_not_heard_is_not_filled_in():
    right = SAFFAT.split()
    skipped = right[:3] + right[4:]                       # زَجْرًا is never heard
    out, _ = per_pass([" ".join(skipped)] * 6, Cfg())
    assert out[-1] == skipped[:len(out[-1])] and "زَجْرًا" not in out[-1] and len(out[-1]) >= 4


def test_a_wrong_harakah_is_committed_as_heard():
    right = SAFFAT.split()
    wrong = right[:2] + ["فَالزَّاجِرَاتُ"] + right[3:]    # damma instead of the canonical kasra
    out, _ = per_pass([" ".join(wrong[:6])] * 6, Cfg())
    assert "فَالزَّاجِرَاتُ" in out[-1] and "فَالزَّاجِرَاتِ" not in out[-1]


def test_decode_is_never_conditioned_on_text():
    seen = []

    class Spy(Scripted):
        def decode(self, samples, params):
            seen.append(params.get("prompt", ""))
            return super().decode(samples, params)

    eng = StreamingEngine(Spy([words_decode(SAFFAT)]), Cfg())
    drive(eng, voiced(8))
    assert seen and set(seen) == {""}


def test_provisional_tail_grows_by_letters_two_passes_agree_on():
    eng = StreamingEngine(Scripted([]), Cfg())

    def step(prev, cur, p=0.95, stable=0):
        eng._update_provisional(cur, [p] * len(cur), stable, prev)
        return list(eng.preview)

    assert step(["فَالتَّا"], ["فَالتَّالِي"]) == ["فَالتَّا"]                 # letters both passes agree on
    assert step(["فَالتَّالِي"], ["فَالتَّالِيَاتِ"]) == ["فَالتَّالِ"]         # ...grow (a letter shows once its diacritic agrees too)
    assert step(["فَالتَّالِيَاتِ"], ["فَالتَّالِيَاتِ"]) == ["فَالتَّالِيَاتِ"]  # whole word
    # a lone conflicting guess can't replace what is shown (hysteresis)
    assert step(["فَالزَّا"], ["فَالزَّاجِر"]) == ["فَالتَّالِيَاتِ"]
    # once that word is committed the provisional tail is dropped
    eng._update_provisional(["فَالتَّالِيَاتِ"], [0.99], 1, ["فَالتَّالِيَاتِ"])
    assert eng.preview == []


def test_provisional_tail_needs_confidence_or_agreement():
    eng = StreamingEngine(Scripted([]), Cfg())
    eng._update_provisional(["كِتَابٌ"], [0.8], 0, ["كِتَابٌ"])        # agreed but not confident
    assert eng.preview == []
    eng._update_provisional(["كِتَابٌ"], [0.95], 0, [])               # confident but only one pass
    assert eng.preview == []
    eng._update_provisional(["كِتَابٌ"], [0.995], 0, [])              # very confident: one pass is enough
    assert eng.preview == ["كِتَابٌ"]


@needs_golden
def test_golden_provisional_tail_is_clean_on_every_fixture(golden):
    for key, (wav, ref, vocab) in fixtures().items():
        audio = _audio_or_skip(wav)
        eng, ems = simulate(golden, audio, Cfg())
        m = metrics(key, audio, ems, eng, ref, vocab, None)
        slack = 0 if ref is not None else 2      # exact recitations: no wrong / retracted letters at all
        assert m["preview_wrong_word"] <= slack, key
        assert m["preview_retractions"] <= slack, key


@needs_golden
def test_golden_recitation_cut_midway_shows_nothing_past_the_cut(golden):
    _audio_or_skip(fixtures()["saffat"][0])
    names = [f"cut-{t}s" for t in (6.3, 8.9, 11.2, 13.4, 15.6, 17.7, 19.5, 21.6, 24.3, 26.8)]
    for r in run_stress(Cfg(), golden, names):
        assert r["committed_words_over"] == 0, r["case"]
        assert r["shown_words_over"] == 0, r["case"]


# Latency budgets (seconds from the word being acoustically recognisable to being on screen), per fixture, for the words
# the recognizer produced. Measured on the golden decodes (mean / p95), budgets leave ~15 % headroom:
#   show   = first time the word is visible, committed or provisional:  saffat 0.53/1.16  sajda-correct 0.64/1.83
#            m-skip 0.59/1.22  m-swap 0.60/1.30  m-repeat-phrase 0.81/2.58  m-wrong-harakah 0.66/1.46
#   commit = fixed text:                                                 saffat 0.77/1.26  sajda-correct 0.88/2.15
#            m-skip 0.84/1.25  m-swap 0.85/1.51  m-repeat-phrase 1.01/2.58  m-wrong-harakah 0.89/1.53
LATENCY_BUDGET = {
    "saffat": dict(show=(0.62, 1.35), commit=(0.90, 1.45)),
    "sajda-correct": dict(show=(0.75, 2.1), commit=(1.0, 2.5)),
    "m-skip-word": dict(show=(0.70, 1.45), commit=(0.97, 1.45)),
    "m-swap-word": dict(show=(0.70, 1.5), commit=(0.98, 1.75)),
    "m-repeat-phrase": dict(show=(0.95, 3.0), commit=(1.17, 3.0)),
    "m-wrong-harakah": dict(show=(0.77, 1.7), commit=(1.02, 1.77)),
}


@needs_golden
def test_golden_per_word_latency_budget(golden):
    for key in LATENCY_BUDGET:
        _audio_or_skip(fixtures()[key][0])
    res = {r["fixture"]: r for r in run(list(LATENCY_BUDGET), Cfg(), golden, want_oracle=True)}
    for key, b in LATENCY_BUDGET.items():
        for tier in ("show", "commit"):
            st = res[key][f"lag_{tier}"]
            assert st["mean"] <= b[tier][0], (key, tier, st)
            assert st["p95"] <= b[tier][1], (key, tier, st)
        assert res[key]["lag_letters"]["mean"] <= res[key]["lag_show"]["mean"] + 0.01, key   # letters never later than words


@needs_golden
def test_golden_the_recognizers_words_reach_the_screen_within_a_pass(golden):
    """From the model first producing a word to it being on screen: median about one pass (0.3 s)."""
    for key in SPOKEN_CLIPS:
        _audio_or_skip(fixtures()[key][0])
    for r in run(SPOKEN_CLIPS, Cfg(), golden, want_oracle=False):
        d = r["engine_delay_show"]
        assert d["p50"] <= 0.4 and d["le07"] >= 0.8, (r["fixture"], d)


# ---------------------------------------------------------------- stalls (a word that never commits)
AN_AM = "الْحَمْدُ لِلَّهِ الَّذِي خَلَقَ السَّمَاوَاتِ وَالْأَرْضَ وَجَعَلَ الظُّلُمَاتِ وَالنُّورَ"


def words_decode_p(text, ps):
    """Per-word probabilities (a low-confidence word in the middle)."""
    toks = []
    for w, p in zip(text.split(), ps):
        toks += [(" " + w[0], p), (w[1:], p)]
    return Decode(text, min(ps), 300, toks)


def test_a_persistently_low_confidence_word_does_not_freeze_the_stream():
    words = AN_AM.split()
    ps = [0.99] * len(words)
    ps[5] = 0.3                                     # "والأرض": the model keeps it but never gets confident
    dec = Scripted([words_decode_p(AN_AM, ps)])
    eng = StreamingEngine(dec, Cfg())
    snaps = drive(eng, voiced(12), step_s=0.3)
    assert words[5] in snaps[-1] and snaps[-1][:len(words)] == words[:len(snaps[-1])]
    assert len(snaps[-1]) >= len(words) - 1          # everything after it flows too


def test_a_very_low_probability_word_still_never_commits():
    words = AN_AM.split()
    ps = [0.99] * len(words)
    ps[5] = 0.05
    eng = StreamingEngine(Scripted([words_decode_p(AN_AM, ps)]), Cfg())
    assert words[5] not in drive(eng, voiced(12), step_s=0.3)[-1]


def test_stream_re_anchors_when_the_committed_tail_keeps_contradicting_the_model():
    first = "الْحَمْدُ لِلَّهِ الَّذِي خَلَقَ السَّمَاوَاتِ"
    later = "وَالْأَرْضَ وَجَعَلَ الظُّلُمَاتِ وَالنُّورَ ثُمَّ الَّذِينَ"      # nothing in common with the committed tail
    eng = StreamingEngine(Scripted([words_decode(first)] * 4 + [words_decode(later)] * 10), Cfg())
    snaps = drive(eng, voiced(10), step_s=0.3)
    assert_append_only(snaps)
    assert "الظُّلُمَاتِ" in snaps[-1]


def test_a_letter_split_over_two_byte_tokens_is_not_a_bad_word():
    """Byte-level BPE can emit one Arabic letter (آ = D8 A2) as two tokens: re-joined it is a normal word."""
    from scripts.streaming.text import is_arabic_only, tokens_to_words
    hi, lo = b"\xd8".decode("utf-8", "surrogateescape"), b"\xa2".decode("utf-8", "surrogateescape")
    toks = [(" \u0648", 0.9), ("\u064e\u0628\u0650\u0627\u0644\u0652" + hi, 0.95), (lo + "\u062e\u0650\u0631\u064e\u0629\u0650", 0.97)]
    (word, p), = tokens_to_words(toks)
    assert word == "وَبِالْآخِرَةِ" and is_arabic_only(word) and p == 0.9

    # ...and the engine commits it (it used to be turned into a placeholder that froze the stream)
    text = "وَالَّذِينَ يُؤْمِنُونَ بِمَا أُنْزِلَ إِلَيْكَ وَمَا أُنْزِلَ مِنْ قَبْلِكَ وَبِالْآخِرَةِ هُمْ يُوقِنُونَ"
    toks = []
    for w in text.split():
        raw = w.encode("utf-8")
        if "آ" in w:                                           # cut the 2-byte letter in half
            i = raw.index("آ".encode("utf-8")) + 1
            parts = [raw[:i], raw[i:]]
        else:
            parts = [raw]
        for k, part in enumerate(parts):
            toks.append(((" " if k == 0 else "") + part.decode("utf-8", "surrogateescape"), 0.99))
    eng = StreamingEngine(Scripted([Decode(text, 0.99, 300, toks)]), Cfg())
    assert "وَبِالْآخِرَةِ" in drive(eng, voiced(8))[-1]


# ---------------------------------------------------------------- the last word when the speaker stops
FATIR = "الْحَمْدُ لِلَّهِ فَاطِرِ السَّمَاوَاتِ وَالْأَرْضِ جَاعِلِ الْمَلَائِكَةِ رُسُلًا أُولِي أَجْنِحَةٍ"


@pytest.mark.parametrize("p_last", [0.9, 0.7, 0.55, 0.35])
def test_the_last_word_is_committed_when_the_speaker_stops(p_last):
    words = FATIR.split()
    ps = [0.99] * len(words)
    ps[-1] = p_last                      # the last word trails off: the model is unsure of it
    audio = np.concatenate([voiced(6), np.zeros(5 * SR, dtype=np.float32)])      # shorter than the window: it never scrolls
    eng = StreamingEngine(Scripted([words_decode_p(FATIR, ps)]), Cfg())
    snaps = drive(eng, audio, step_s=0.2)
    assert_append_only(snaps)
    assert snaps[-1] == words


def test_words_seen_only_after_the_audio_ends_are_not_finalized():
    """An abrupt end makes whisper invent a continuation for a pass or two: not committed at end of utterance."""
    words = FATIR.split()
    real, junk = words_decode_p(" ".join(words[:6]), [0.99] * 6), words_decode_p(" ".join(words[:6] + ["رُسُلًا"]), [0.99] * 6 + [0.4])
    speech = voiced(6)
    audio = np.concatenate([speech, np.zeros(4 * SR, dtype=np.float32)])
    dec = Scripted([lambda s: real if np.abs(s[-int(0.5 * SR):]).max() > 0.01 else junk])
    eng = StreamingEngine(dec, Cfg())
    assert "رُسُلًا" not in drive(eng, audio, step_s=0.2)[-1]
