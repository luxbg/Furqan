"""The mistake sounds in Quran/Resources, loudness matched (-24 LUFS, loudest 200 ms). Rewrites them; plays nothing."""
import os, wave, numpy as np
from scipy.signal import lfilter, butter, sosfilt, fftconvolve
SR = 48000
rng = np.random.default_rng(11)
def t(d): return np.arange(int(d*SR))/SR
def env(x, a, tau): return np.clip(x/a, 0, 1)**2 * np.exp(-np.maximum(x-a, 0)/tau)
def modes(d, a, *m):  # (freq, gain, decay seconds): a struck object
    x = t(d); return sum(g*np.sin(2*np.pi*f*x)*env(x, a, k) for f, g, k in m)
def noise(d, lo, hi): return sosfilt(butter(2, [lo, hi], 'bandpass', fs=SR, output='sos'), rng.standard_normal(int(d*SR)))
def glide(d, f0, f1, tau):
    x = t(d); f = f1 + (f0-f1)*np.exp(-x/tau); return np.sin(2*np.pi*np.cumsum(f)/SR)
def hann(d): return np.sin(np.pi*t(d)/d)**2
def at(d, *parts):
    y = np.zeros(int(d*SR))
    for off, g, s in parts:
        i = int(off*SR); n = min(len(s), len(y)-i); y[i:i+n] += g*s[:n]
    return y
def room(y, wet=.12, d=.18):  # a little space, so nothing sounds bone dry
    ir = noise(d, 300, 6000)*np.exp(-t(d)/(d/5)); ir /= np.sqrt((ir*ir).sum())
    tail = fftconvolve(y, ir); out = wet*tail; out[:len(y)] += y; return out

def glass():   return room(modes(.35,.001,(1480,1,.07),(2394,.5,.05),(3720,.25,.03)))
def crystal(): return room(modes(.6,.004,(1175,1,.14),(1186,.8,.14),(1760,.45,.1),(2637,.15,.06)), .2, .25)
def echo():
    p = modes(.14,.004,(1318,1,.035),(2636,.12,.02))
    return room(at(.55,(0,1,p),(.15,.4,p),(.3,.16,p)), .22, .25)
def bamboo():
    x = t(.3); body = modes(.3,.004,(520,1,.075),(1560,.32,.035),(2600,.1,.02))
    return room(body + .25*noise(.3,900,2500)*env(x,.002,.012))
def pebble():
    x = t(.1); k = noise(.1,1500,3800)*env(x,.0006,.006) + .8*modes(.1,.0006,(1250,1,.012))
    return room(at(.2,(0,1,k),(.065,.55,k)), .18)
def stepDown():
    def n(f, d): x = t(d); return sum(np.sin(2*np.pi*f*k*x)/k**1.8 for k in (1,3,5))*env(x,.012,.09)*np.clip((d-x)/.03,0,1)
    return room(at(.34,(0,1,n(523,.12)),(.14,1,n(415,.18))))
def heartbeat():
    def k(f): x = t(.13); return glide(.13,f*1.6,f,.012)*env(x,.004,.03) + .12*noise(.13,500,1500)*env(x,.002,.008)
    return room(at(.36,(0,1,k(430)),(.17,.75,k(380))), .1)
def kweight(y):
    y = lfilter([1.53512485958697,-2.69169618940638,1.19839281085285],[1,-1.69065929318241,.73248077421585], y)
    return lfilter([1,-2,1],[1,-1.99004745483398,.99007225036621], y)
def loud(y, n=int(.2*SR)):
    z = np.concatenate([np.zeros(n), kweight(np.concatenate([y, np.zeros(SR//2)]))])
    c = np.concatenate([[0], np.cumsum(z*z)])
    return -0.691 + 10*np.log10(((c[n:]-c[:-n])/n).max())

out = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "Quran", "Resources")
for fn in (glass, crystal, echo, bamboo, pebble, stepDown, heartbeat):
    y = fn()
    y = y[:np.nonzero(np.abs(y) > np.abs(y).max()*.004)[0][-1]+1]  # trim below -48 dB
    fade = int(.015*SR); y[-fade:] *= np.linspace(1,0,fade)
    y *= 10**((-12 - loud(y))/20)  # loud on purpose: it has to cut through the reciter's own voice
    y = np.tanh(y); y *= 10**(-1/20) / np.abs(y).max()  # soft limit, peak -1 dBFS
    assert np.abs(y).max() <= 10**(-1/20) + 1e-6, fn.__name__
    with wave.open(f"{out}/mistake-{fn.__name__}.wav","wb") as w:
        w.setnchannels(1); w.setsampwidth(2); w.setframerate(SR); w.writeframes(np.round(y*32767).astype('<i2').tobytes())
