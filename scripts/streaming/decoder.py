"""Whisper decode (ctypes shim over the app's whisper.cpp) + a disk cache so
strategy experiments replay instantly and deterministically."""
import ctypes
import hashlib
import json
import subprocess
import time
from dataclasses import dataclass
from pathlib import Path

import numpy as np

ROOT = Path(__file__).resolve().parent.parent.parent
import os
MODEL = Path(os.environ.get("QURAN_MODEL", ROOT / "Quran/Resources/ggml-model-q4_0.bin"))
CACHE = ROOT / "scripts/.debug_cache"
SR = 16_000


@dataclass
class Decode:
    text: str
    min_p: float
    ms: int
    tokens: list = None   # [(token text, prob)] excluding special tokens


# Decode-side knobs (everything else lives in engine.Cfg). Defaults = app.
DECODE_DEFAULTS = dict(
    ctx_margin=64, ctx_rounding=64, n_threads=4, no_speech_thold=0.5, temperature=0.0,
    suppress_blank=True, no_context=True, single_segment=True, max_tokens=0, prompt="",
)


def build_shim() -> ctypes.CDLL:
    CACHE.mkdir(exist_ok=True)
    lib = CACHE / "libqtshim.dylib"
    src = ROOT / "scripts/debug_whisper_shim.c"
    if not lib.exists() or lib.stat().st_mtime < src.stat().st_mtime:
        inc = ROOT / "vendor/whisper/include"
        archive = ROOT / "vendor/whisper/lib/libwhisper-all.a"
        subprocess.run(
            ["clang", "-O2", "-shared", "-o", str(lib), str(src), f"-I{inc}",
             f"-Wl,-force_load,{archive}", "-lc++",
             "-framework", "Accelerate", "-framework", "Metal", "-framework", "Foundation"],
            check=True,
        )
    dll = ctypes.CDLL(str(lib))
    dll.qt_init.restype = ctypes.c_void_p
    dll.qt_init.argtypes = [ctypes.c_char_p]
    dll.qt_transcribe.restype = ctypes.c_int
    dll.qt_transcribe.argtypes = [
        ctypes.c_void_p, ctypes.c_void_p, ctypes.c_int, ctypes.c_char_p, ctypes.c_int,
        ctypes.c_int, ctypes.c_int, ctypes.c_int, ctypes.c_float,
        ctypes.c_float, ctypes.c_int, ctypes.c_int, ctypes.c_int,
        ctypes.c_int, ctypes.c_char_p, ctypes.POINTER(ctypes.c_float),
        ctypes.c_char_p, ctypes.c_int,
    ]
    dll.qt_free.restype = None
    dll.qt_free.argtypes = [ctypes.c_void_p]
    return dll


class ShimDecoder:
    def __init__(self):
        self.dll = build_shim()
        self.handle = self.dll.qt_init(str(MODEL).encode())
        if not self.handle:
            raise SystemExit(f"failed to load {MODEL}")
        self._out = ctypes.create_string_buffer(1 << 16)
        self._toks = ctypes.create_string_buffer(1 << 17)
        self.decode(np.zeros(SR, dtype=np.float32), {})  # Metal warm-up

    def decode(self, samples: np.ndarray, params: dict) -> Decode:
        c = {**DECODE_DEFAULTS, **params}
        win = np.ascontiguousarray(samples, dtype=np.float32)
        mp = ctypes.c_float(1)
        t0 = time.time()
        self.dll.qt_transcribe(
            self.handle, win.ctypes.data, len(win), self._out, len(self._out),
            int(c["ctx_margin"]), int(c["ctx_rounding"]), int(c["n_threads"]),
            float(c["no_speech_thold"]), float(c["temperature"]), int(c["suppress_blank"]),
            int(c["no_context"]), int(c["single_segment"]), int(c["max_tokens"]),
            c["prompt"].encode(), ctypes.byref(mp), self._toks, len(self._toks),
        )
        toks = []
        # Byte-level BPE can split one Arabic letter (آ أ ...) across two tokens: keep the raw bytes
        # (surrogateescape) so tokens_to_words can re-join them before decoding.
        for rec in self._toks.value.split(b"\x1e"):
            if b"\t" in rec:
                f = rec.split(b"\t", 4)       # QT_TS set: p, t0, t1, t_dtw (10 ms units), text
                if len(f) == 5:
                    toks.append((f[4].decode("utf-8", "surrogateescape"), float(f[0]), int(f[1]), int(f[2]), int(f[3])))
                else:
                    toks.append((f[1].decode("utf-8", "surrogateescape"), float(f[0])))
        return Decode(self._out.value.decode("utf-8", "replace").strip(), float(mp.value),
                      int((time.time() - t0) * 1000), toks)

    def close(self):
        self.dll.qt_free(self.handle)


class CachedDecoder:
    """Replays a stored decode (text, min_p, ms) for an identical window +
    params; otherwise runs `inner` (lazily created) and stores it."""

    def __init__(self, path: Path, inner_factory=None):
        self.path = path
        self.store: dict = json.loads(path.read_text()) if path.exists() else {}
        self._factory = inner_factory
        self._inner = None
        self.dirty = False
        self.misses = 0
        self.used: set[str] = set()   # keys touched (for exporting a golden subset)

    def decode(self, samples: np.ndarray, params: dict) -> Decode:
        c = {**DECODE_DEFAULTS, **params}
        h = hashlib.sha1(np.ascontiguousarray(samples, dtype=np.float32).tobytes())
        h.update(json.dumps(c, sort_keys=True).encode())
        key = h.hexdigest()
        self.used.add(key)
        hit = self.store.get(key)
        if hit:
            return Decode(**hit)
        if self._inner is None:
            if self._factory is None:
                raise KeyError("decode not in cache and no model available")
            self._inner = self._factory()
        self.misses += 1
        d = self._inner.decode(samples, params)
        self.store[key] = dict(text=d.text, min_p=d.min_p, ms=d.ms, tokens=d.tokens)
        self.dirty = True
        return d

    def save(self):
        if self.dirty:
            self.path.parent.mkdir(exist_ok=True)
            self.path.write_text(json.dumps(self.store))
            self.dirty = False

    def close(self):
        self.save()
        if self._inner:
            self._inner.close()


class GoldenDecoder:
    """Replays recorded decodes only (no model, no Metal) - for CI tests.
    A window that isn't in the golden file means the engine's behaviour
    changed; regenerate with `python3 -m scripts.streaming.golden`."""

    def __init__(self, path: Path):
        import gzip
        self.store = json.loads(gzip.open(path, "rt").read())

    def decode(self, samples: np.ndarray, params: dict) -> Decode:
        c = {**DECODE_DEFAULTS, **params}
        h = hashlib.sha1(np.ascontiguousarray(samples, dtype=np.float32).tobytes())
        h.update(json.dumps(c, sort_keys=True).encode())
        hit = self.store.get(h.hexdigest())
        if hit is None:
            raise KeyError("window not in golden decodes - regenerate (python3 -m scripts.streaming.golden)")
        return Decode(**hit)

    def save(self):
        pass

    def close(self):
        pass
