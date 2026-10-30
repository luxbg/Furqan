"""Speech enhancement chain in front of Whisper (offline prototype; port to Swift/vDSP once a config wins).

Stages (all toggleable via `Enh`): DC/high-pass -> spectral denoise (min-stats noise PSD + decision-directed
Wiener) -> late-reverb suppression (Habets/Lebart) -> consonant clarity (tilt EQ) -> leveler (lifts quiet
phrase tails / soft final letters) -> peak-safe loudness normalisation.
"""
from dataclasses import dataclass

import numpy as np
from scipy import signal

SR = 16_000
NFFT, HOP = 512, 128


@dataclass
class Enh:
    hp_hz: float = 70.0
    denoise: bool = True
    floor_db: float = -25.0      # max suppression; mild floors avoid musical noise / eaten consonants
    dd_alpha: float = 0.9       # decision-directed smoothing
    dereverb: bool = True
    rt60: float = 0.5            # assumed room decay (s)
    derev_over: float = 1.0      # late-reverb over-subtraction
    wpe: bool = False            # nara_wpe linear dereverb (batch)
    wpe_taps: int = 10
    wpe_delay: int = 3
    wpe_iter: int = 3
    mix: float = 1.0             # wet share of the denoise/dereverb output (rest = dry input)
    slow_agc: bool = False       # causal: running speech level, ~4 s time constant (what the live mic can do)
    static_gain: bool = False    # one global RMS normalisation instead of the envelope leveler
    tilt_db: float = 6.0         # high-shelf boost above ~2.5 kHz (consonant energy)
    level: bool = True
    level_target_db: float = -20.0
    max_boost_db: float = 18.0
    norm_peak_db: float = -1.0


def _stft(x):
    f, t, z = signal.stft(x, SR, window="hann", nperseg=NFFT, noverlap=NFFT - HOP, boundary="zeros", padded=True)
    return z


def _istft(z, n):
    _, x = signal.istft(z, SR, window="hann", nperseg=NFFT, noverlap=NFFT - HOP, boundary=True)
    x = x[:n]
    return np.pad(x, (0, n - len(x)))


def _noise_psd(p: np.ndarray, win_frames: int = 500, pct: float = 15.0, bias: float = 1.8) -> np.ndarray:
    """Causal noise tracker: low percentile of the smoothed PSD over the last ~4 s (speech is never present in
    every frame of a bin; a percentile is steadier than a raw minimum)."""
    sm = np.empty_like(p)
    sm[:, 0] = p[:, 0]
    for t in range(1, p.shape[1]):
        sm[:, t] = 0.8 * sm[:, t - 1] + 0.2 * p[:, t]
    out = np.empty_like(p)
    for t in range(p.shape[1]):
        lo = max(0, t - win_frames)
        out[:, t] = np.percentile(sm[:, lo:t + 1], pct, axis=1)
    return out * bias


def denoise(x, floor_db, dd_alpha, over=1.2):
    z = _stft(x)
    p = np.abs(z) ** 2
    n = over * _noise_psd(p) + 1e-12
    gmin = 10 ** (floor_db / 20)
    g = np.ones_like(p)
    prev = p[:, 0]
    for t in range(p.shape[1]):
        post = p[:, t] / n[:, t]
        prior = dd_alpha * (prev / n[:, t]) + (1 - dd_alpha) * np.maximum(post - 1, 0)
        gt = np.maximum(prior / (1 + prior), gmin)
        g[:, t] = gt
        prev = (gt ** 2) * p[:, t]
    # light spectral smoothing of the gain kills isolated "musical" bins
    g = signal.convolve2d(g, np.ones((3, 1)) / 3, mode="same", boundary="symm")
    return _istft(z * g, len(x))


def dereverb(x, rt60, over, gfloor_db=-12.0):
    """Late reverb PSD ~ exp(-2*delta*Td) * |Y(t - Td)|^2, delta = 3 ln10 / RT60 (Habets)."""
    z = _stft(x)
    p = np.abs(z) ** 2
    td = 0.05                                   # early/late split (s)
    k = int(td * SR / HOP)
    decay = np.exp(-2 * (3 * np.log(10) / rt60) * td)
    late = np.zeros_like(p)
    late[:, k:] = decay * p[:, :-k]
    late = signal.convolve2d(late, np.ones((1, 5)) / 5, mode="same", boundary="symm")
    g = np.maximum(1 - over * late / (p + 1e-12), 10 ** (gfloor_db / 10))
    return _istft(z * np.sqrt(g), len(x))


def wpe_dereverb(x, taps, delay, iters):
    from nara_wpe.wpe import wpe_v8
    z = _stft(x)                                    # (F, T)
    # nara_wpe wants (F, D, T)
    out = wpe_v8(z[:, None, :], taps=taps, delay=delay, iterations=iters, statistics_mode="full")[:, 0, :]
    return _istft(out, len(x))


def slow_agc(x, target_db, max_boost_db=30.0, tau_s=4.0, boost_only=True):
    """Causal gain: track the RMS of the louder frames (>= running mean of frame levels) with a slow time
    constant and apply target/level. No look-ahead, so it runs on the live mic."""
    frame = 160
    n = len(x) // frame
    rms = np.sqrt((x[: n * frame].reshape(n, frame) ** 2).mean(axis=1)) + 1e-9
    target = 10 ** (target_db / 20)
    gmax = 10 ** (max_boost_db / 20)
    a = 1 - np.exp(-frame / SR / tau_s)
    lvl, mean = rms[0], rms[0]
    gain = np.empty(n)
    for i in range(n):
        mean += 0.01 * (rms[i] - mean)
        if rms[i] >= mean:
            lvl += (a if i > 100 else 0.2) * (rms[i] - lvl)
        gain[i] = min(gmax, target / lvl)
        if boost_only:
            gain[i] = max(1.0, gain[i])
    gfull = np.interp(np.arange(len(x)), (np.arange(n) + 0.5) * frame, gain)
    return x * gfull


def tilt_eq(x, db):
    if db == 0:
        return x
    # RBJ high shelf @ 2.5 kHz
    A = 10 ** (db / 40)
    w0 = 2 * np.pi * 2500 / SR
    al = np.sin(w0) / 2 * np.sqrt(2)
    c = np.cos(w0)
    b = [A * ((A + 1) + (A - 1) * c + 2 * np.sqrt(A) * al), -2 * A * ((A - 1) + (A + 1) * c),
         A * ((A + 1) + (A - 1) * c - 2 * np.sqrt(A) * al)]
    a = [(A + 1) - (A - 1) * c + 2 * np.sqrt(A) * al, 2 * ((A - 1) - (A + 1) * c), (A + 1) - (A - 1) * c - 2 * np.sqrt(A) * al]
    return signal.lfilter(b, a, x)


def leveler(x, target_db, max_boost_db):
    """Envelope follower AGC: fast attack down, slow release up; gain capped, and frozen in silence so noise
    isn't pumped up between phrases. Lifts quiet trailing letters toward the phrase level."""
    frame = 160                                  # 10 ms
    n = len(x) // frame
    if n < 2:
        return x
    rms = np.sqrt((x[: n * frame].reshape(n, frame) ** 2).mean(axis=1)) + 1e-9
    floor = np.percentile(rms, 10)
    target = 10 ** (target_db / 20)
    gmax = 10 ** (max_boost_db / 20)
    gain = np.ones(n)
    g = 1.0
    for i in range(n):
        want = min(gmax, target / rms[i])
        if rms[i] < floor * 2.0:                 # silence/noise: hold
            want = g
        coef = 0.5 if want < g else 0.02         # attack fast, release slow
        g += coef * (want - g)
        gain[i] = g
    gfull = np.interp(np.arange(len(x)), (np.arange(n) + 0.5) * frame, gain)
    return x * gfull


def enhance(x: np.ndarray, c: Enh = Enh()) -> np.ndarray:
    x = np.asarray(x, dtype=np.float64)
    x = x - x.mean()
    if c.hp_hz:
        x = signal.sosfilt(signal.butter(4, c.hp_hz, "hp", fs=SR, output="sos"), x)
    dry = x
    if c.wpe:
        x = wpe_dereverb(x, c.wpe_taps, c.wpe_delay, c.wpe_iter)
    if c.denoise:
        x = denoise(x, c.floor_db, c.dd_alpha)
    if c.dereverb:
        x = dereverb(x, c.rt60, c.derev_over)
    if c.mix < 1.0:
        x = c.mix * x + (1 - c.mix) * dry
    x = tilt_eq(x, c.tilt_db)
    if c.slow_agc:
        x = slow_agc(x, c.level_target_db)
    elif c.static_gain:
        act = np.abs(x) > np.percentile(np.abs(x), 60)
        x = x * (10 ** (c.level_target_db / 20) / (np.sqrt(np.mean(x[act] ** 2)) + 1e-9))
    elif c.level:
        x = leveler(x, c.level_target_db, c.max_boost_db)
    pk = np.abs(x).max()
    if c.norm_peak_db is not None and pk > 0:
        x = x * (10 ** (c.norm_peak_db / 20) / pk)
    return x.astype(np.float32)


# --- test degradations -------------------------------------------------------------------------------------
def degrade(x, snr_db=None, rt60=None, gain_db=0.0, seed=0, match_level=True):
    rng = np.random.default_rng(seed)
    y = np.asarray(x, dtype=np.float64)
    if rt60:
        n = int(rt60 * SR)
        ir = rng.standard_normal(n) * np.exp(-6.9 * np.arange(n) / n)
        ir[0] = 1.0
        ir[1:int(0.004 * SR)] *= 0.2
        y = signal.fftconvolve(y, ir / np.abs(ir).sum() * 4, mode="full")[: len(y)]
    if snr_db is not None:
        # pink-ish noise
        w = rng.standard_normal(len(y))
        b, a = signal.butter(1, 1500, fs=SR)
        noise = signal.lfilter(b, a, w)
        ps = np.mean(y ** 2)
        noise *= np.sqrt(ps / 10 ** (snr_db / 10) / np.mean(noise ** 2))
        y = y + noise
    if rt60 and match_level:
        y = y * (np.sqrt(np.mean(np.asarray(x, dtype=np.float64) ** 2)) / (np.sqrt(np.mean(y ** 2)) + 1e-12))
    y = y * 10 ** (gain_db / 20)
    return np.clip(y, -1, 1).astype(np.float32)


# --- off-the-shelf neural denoisers via sherpa-onnx (GTCRN, DPDFNet = DeepFilterNet-family) -------------------
_NN = {}


def nn_denoise(x: np.ndarray, model: str = "dpdfnet4") -> np.ndarray:
    import sherpa_onnx as so
    from .decoder import CACHE
    if model not in _NN:
        mc = so.OfflineSpeechDenoiserModelConfig()
        path = str(CACHE / "enh_models" / f"{model}.onnx")
        if model.startswith("gtcrn"):
            mc.gtcrn = so.OfflineSpeechDenoiserGtcrnModelConfig(model=path)
        else:
            mc.dpdfnet = so.OfflineSpeechDenoiserDpdfNetModelConfig(model=path)
        mc.num_threads = 2
        _NN[model] = so.OfflineSpeechDenoiser(so.OfflineSpeechDenoiserConfig(model=mc))
    d = _NN[model]
    out = d.run(np.asarray(x, dtype=np.float32), SR)
    y = np.asarray(out.samples, dtype=np.float32)
    if out.sample_rate != SR:
        y = signal.resample_poly(y, SR, out.sample_rate).astype(np.float32)
    return y
