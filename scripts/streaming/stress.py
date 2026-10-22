"""Synthetic non-recitation / adversarial audio for the hallucination checks.
Each case: (audio, expected) where expected is None (nothing may be output)
or the reference words the recitation inside it should produce."""
import subprocess
import wave

import numpy as np

from .decoder import CACHE, SR


def _noise(seconds, rms, seed):
    return (np.random.default_rng(seed).normal(0, rms, int(seconds * SR))).astype(np.float32)


def _say(text: str, name: str) -> np.ndarray:
    CACHE.mkdir(exist_ok=True)
    aiff, wav = CACHE / f"{name}.aiff", CACHE / f"{name}.wav"
    if not wav.exists():
        subprocess.run(["say", "-o", str(aiff), text], check=True)
        subprocess.run(["afconvert", "-f", "WAVE", "-d", "LEI16@16000", "-c", "1", str(aiff), str(wav)], check=True)
    w = wave.open(str(wav))
    return np.frombuffer(w.readframes(w.getnframes()), dtype=np.int16).astype(np.float32) / 32768


def cases(recitation: np.ndarray) -> dict:
    """recitation: a clean recitation to splice (As-Saffat 1-7)."""
    room = _noise(1.0, 0.003, 1)
    hum = 0.05 * sum(np.sin(2 * np.pi * f * np.arange(15 * SR) / SR) / k for k, f in enumerate((100, 200, 300), 1))
    clicks = np.zeros(15 * SR, dtype=np.float32)
    clicks[::SR // 2] = 0.8
    english = _say("The quick brown fox jumps over the lazy dog. Please subscribe to the channel and "
                   "thank you for watching this video today.", "stress_english")
    r = recitation
    cuts = {f"cut-{t}s": (r[:int(t * SR)], ("cut", t)) for t in (6.3, 8.9, 11.2, 13.4, 15.6, 17.7, 19.5, 21.6, 24.3, 26.8)}
    return {**cuts,
        "silence": (_noise(20, 0.001, 2), None),
        "noise-0.01": (_noise(15, 0.01, 3), None),
        "noise-0.03": (_noise(15, 0.03, 4), None),
        "noise-0.08": (_noise(15, 0.08, 5), None),
        "hum": (hum.astype(np.float32), None),
        "clicks": (clicks, None),
        "english-speech": (english, None),
        # recitation with a long silent pause spliced in; text must resume cleanly
        "pause-8s": (np.concatenate([r[:14 * SR], np.tile(room, 8), r[14 * SR:]]), "recitation"),
        # noise burst before the recitation starts
        "noise-then-recitation": (np.concatenate([_noise(6, 0.03, 6), r]), "recitation"),
        # recitation, then a long tail of noise
        "recitation-then-noise": (np.concatenate([r, _noise(10, 0.03, 7)]), "recitation"),
    }
