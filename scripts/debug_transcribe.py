#!/usr/bin/env python3
"""Debug view: live mic -> streaming transcription engine -> browser
(KFGQPC Uthmanic Hafs font). No ayah matching.

    python3 scripts/debug_transcribe.py [--port 8765] [--no-open] [--file recording.m4a]

Committed words (solid) only ever append; the unstable tail is shown as a
lighter provisional tail. All engine knobs are live-editable on the page;
the log shows every decode pass (raw text, why a pass was discarded).
The engine itself lives in scripts/streaming/ and is the same code the
replay harness (python3 -m scripts.streaming.eval) measures.
"""
import argparse
import asyncio
import json
import sys
import threading
import time
import webbrowser
from dataclasses import fields
from pathlib import Path

import numpy as np
import sounddevice as sd
from aiohttp import web

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT))

from scripts.streaming.decoder import DECODE_DEFAULTS, SR, Decode, ShimDecoder  # noqa: E402
from scripts.streaming.engine import Cfg, StreamingEngine  # noqa: E402
from scripts.streaming.text import has_loop, skeleton  # noqa: E402

FONT = Path.home() / "Library/Fonts/UthmanicHafs_V22.ttf"

# name: (type, min, max, step, label). Defaults come from Cfg / DECODE_DEFAULTS.
KNOBS = {
    "window_s": (float, 1, 30, 0.5, "window (s) - audio re-decoded each pass"),
    "hop_s": (float, 0.05, 3, 0.05, "min new audio before a pass (s)"),
    "speech_gate": (bool, 0, 1, 1, "only decode if speech in last ~1s"),
    "vad_floor": (float, 0, 0.1, 0.002, "VAD abs threshold (RMS)"),
    "vad_mult": (float, 1, 10, 0.5, "VAD x noise floor"),
    "voicing": (int, 0, 10, 1, "voiced loud frames needed in last ~1s (0 = energy only)"),
    "pad_to_window": (bool, 0, 1, 1, "left-pad short (cold start) windows with silence"),
    "agree": (int, 1, 5, 1, "passes that must agree to commit a word"),
    "agree_suspect": (int, 1, 6, 1, "...for suspicious words (low p / near-duplicate neighbour)"),
    "suspect_p": (float, 0, 1, 0.05, "word prob below this is suspicious"),
    "hold_last": (bool, 0, 1, 1, "hold the hypothesis' last word (until another follows / silence)"),
    "last_p": (float, 0, 1, 0.01, "...unless its prob is >= this (0 = never)"),
    "silence_flush": (bool, 0, 1, 1, "commit skeleton-agreed words on trailing silence"),
    "flush_p": (float, 0, 1, 0.05, "min word prob on the silence-flush path"),
    "min_commit_p": (float, 0, 1, 0.05, "a word below this prob never commits"),
    "p_commit": (float, 0, 1, 0.05, "extra min word prob to commit (every agreeing pass)"),
    "guard_loops": (bool, 0, 1, 1, "discard passes with loops / mostly non-Arabic; bad words block commits"),
    "max_wps": (float, 1, 12, 0.5, "discard pass above this words/sec"),
    "min_p_floor": (float, 0, 1, 0.05, "discard pass if min token prob below"),
    "min_mean_p": (float, 0, 1, 0.05, "discard pass if mean word prob below"),
    "provisional": (bool, 0, 1, 1, "lighter in-progress tail that grows letter by letter"),
    "prov_p": (float, 0, 1, 0.05, "provisional word min prob"),
    "prov_single_p": (float, 0, 1, 0.005, "provisional word shown after one pass above this prob"),
    "prov_min_letters": (int, 1, 6, 1, "letters that must agree before a partial word shows"),
    "prov_max": (int, 1, 6, 1, "max provisional words"),
    "prov_hyst": (int, 1, 5, 1, "passes a conflicting provisional must persist"),
    "pad_s": (float, 0, 30, 0.5, "pad windows to this length in s (0 = window_s)"),
    "ctx_margin": (int, -1, 512, 8, "encoder ctx margin frames (-1 = full 30s)"),
    "ctx_rounding": (int, 1, 512, 1, "encoder ctx rounding"),
    "n_threads": (int, 1, 12, 1, "threads"),
    "no_speech_thold": (float, 0, 1, 0.05, "no_speech_thold"),
    "temperature": (float, 0, 1, 0.1, "temperature"),
    "suppress_blank": (bool, 0, 1, 1, "suppress_blank"),
    "no_context": (bool, 0, 1, 1, "no_context"),
    "single_segment": (bool, 0, 1, 1, "single_segment"),
    "max_tokens": (int, 0, 400, 8, "max tokens per pass (0 = no limit)"),
    "paused": (bool, 0, 1, 1, "pause decoding"),
}
CFG_FIELDS = {f.name for f in fields(Cfg)}


def defaults() -> dict:
    base = Cfg()
    d = {k: getattr(base, k) for k in KNOBS if k in CFG_FIELDS}
    d.update({k: DECODE_DEFAULTS[k] for k in KNOBS if k in DECODE_DEFAULTS})
    d["paused"] = False
    return d


HTML = """<!doctype html><meta charset=utf-8><title>transcript</title>
<style>
@font-face{font-family:Uthmani;src:url(/font.ttf)}
body{margin:0;background:#faf7f0;color:#111;font-family:system-ui;display:flex;min-height:100vh}
#side{width:330px;flex:none;padding:16px;background:#eee8da;font-size:12px;overflow:auto;height:100vh;box-sizing:border-box}
#side label{display:block;margin:8px 0 2px}
#side .row{display:flex;gap:6px;align-items:center}
#side input[type=range]{flex:1}
#side input[type=number]{width:64px}
button{margin:2px 4px 2px 0}
#main{flex:1;min-width:0;height:100vh;overflow:auto}
#t{font-family:Uthmani,serif;font-size:56px;line-height:2;direction:rtl;text-align:right;padding:24px 40px;min-height:30vh}
#t .p{color:#aaa;transition:opacity 70ms linear}
#m{font-size:13px;color:#777;padding:0 40px 12px;font-family:ui-monospace,monospace}
#log{padding:0 40px 40px}
.e{display:flex;gap:12px;align-items:baseline;border-top:1px solid #ddd;padding:4px 0;font-size:12px;font-family:ui-monospace,monospace}
.e .i{color:#777;white-space:nowrap;flex:none;width:300px}
.e .x{font-family:Uthmani,serif;font-size:26px;direction:rtl;text-align:right;flex:1}
.e.loop{background:#fde2e2}.e.skip{background:#fdf0d6}
.e b{color:#0a7a2f}
</style>
<div id=side><b>settings</b> (live)
<div id=ctl></div>
<p><button onclick="post('/reset_text')">reset transcript</button>
<button onclick="post('/clear')">clear audio buffer</button>
<button onclick="post('/reset')">defaults</button></p></div>
<div id=main><div id=t></div><div id=m></div><div id=log></div></div>
<script>
let KN={},built=false,lastId=-1,cw=[],lat=[],eng=[],ES=null;
function post(u,b){return fetch(u,{method:'POST',headers:{'content-type':'application/json'},body:JSON.stringify(b||{})}).then(()=>{built=false;if(u!='/config'){lastId=-1;if(u!='/clear')document.getElementById('log').innerHTML=''}loadState()})}
function build(cfg){
  const c=document.getElementById('ctl');c.innerHTML='';
  for(const [k,[ty,mn,mx,st,lb]] of Object.entries(KN)){
    const w=document.createElement('div');
    if(ty==='bool'){
      w.innerHTML=`<label><input type=checkbox ${cfg[k]?'checked':''}> ${lb}</label>`;
      w.querySelector('input').onchange=e=>post('/config',{[k]:e.target.checked});
    }else{
      w.innerHTML=`<label>${lb}</label><div class=row><input type=range min=${mn} max=${mx} step=${st} value=${cfg[k]}><input type=number min=${mn} max=${mx} step=${st} value=${cfg[k]}></div>`;
      const [r,n]=w.querySelectorAll('input');
      const set=v=>{r.value=n.value=v;post('/config',{[k]:+v})};
      r.oninput=()=>{n.value=r.value};r.onchange=()=>set(r.value);n.onchange=()=>set(n.value);
    }
    c.appendChild(w);
  }
  built=true;
}
function esc(s){return s.replace(/[&<>]/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;'}[c]))}
async function loadState(){
  try{const s=await (await fetch('/state')).json();KN=s.knobs;
    if(!built&&!document.activeElement.closest('#side'))build(s.cfg)}catch(e){}
}
const T=document.getElementById('t'),PV=document.createElement('span'),PH=document.createElement('span');
PV.className='p';PV.id='pv';let pvText='';
function wordSpan(w){const e=document.createElement('span');e.className='w';e.textContent=w+' ';return e}
function render(s){
  const c=s.committed;
  // append-only: keep existing committed spans; rebuild only if history changed (reset)
  let same=c.length>=cw.length;
  for(let i=0;same&&i<cw.length;i++)if(cw[i]!==c[i])same=false;
  if(!same){T.textContent='';cw=[];pvText=''}
  if(PH.parentNode)PH.remove();
  for(let i=cw.length;i<c.length;i++){T.insertBefore(wordSpan(c[i]),PV.parentNode?PV:null);cw.push(c[i])}
  const pt=s.preview.join(' ');
  if(!PV.parentNode)T.appendChild(PV);
  if(pt!==pvText){pvText=pt;PV.style.transition='none';PV.style.opacity=.45;PV.textContent=pt;void PV.offsetWidth;PV.style.transition='';PV.style.opacity=1}
  if(!c.length&&!pt){PV.remove();PH.textContent=s.status;T.appendChild(PH)}
}
function onEvent(ev){
  const now=Date.now(),s=JSON.parse(ev.data);
  render(s);
  lat.push(now-s.t_server);if(lat.length>20)lat.shift();
  if(s.engine_to_push_ms!=null){eng.push(s.engine_to_push_ms);if(eng.length>20)eng.shift()}
  const avg=a=>a.length?(a.reduce((x,y)=>x+y,0)/a.length).toFixed(1):'-';
  document.getElementById('m').textContent=`${s.status} | pass ${s.pass_ms}ms | window ${s.window_s.toFixed(1)}s | passes ${s.n} | committed ${s.committed.length} words | UI latency ${avg(lat)}ms (last ${lat.length}) | engine->push ${avg(eng)}ms`;
  const e=s.log_entry;
  if(e&&e.id>lastId){lastId=e.id;
    const L=document.getElementById('log'),d=document.createElement('div');d.className='e'+(e.loop?' loop':'')+(e.skipped?' skip':'');
    d.innerHTML=`<span class=i>#${e.id} ${e.ms}ms ${e.words}w ${e.skipped?'<b style=color:#b45309>DISCARDED: '+e.skipped+'</b>':''}${e.new?' <b>+'+e.new+'</b>':''}${(!e.new&&e.why)?' <i style=color:#888>waiting: '+e.why+'</i>':''}</span><span class=x>${esc(e.text)}</span>`;
    L.prepend(d); while(L.children.length>150)L.lastChild.remove();}
}
loadState();
ES=new EventSource('/events');ES.onmessage=onEvent;
</script>"""


class StubDecoder:
    """Fake decoder: reveals one more word of a fixed sentence per 0.7s of audio."""
    WORDS = "وَالصَّافَّاتِ صَفًّا فَالزَّاجِرَاتِ زَجْرًا فَالتَّالِيَاتِ ذِكْرًا".split()

    def decode(self, samples, params) -> Decode:
        n = min(len(self.WORDS), int(len(samples) / SR / 0.7))
        toks = []
        for w in self.WORDS[:n]:
            toks += [(" " + w[0], 0.99), (w[1:], 0.99)]
        return Decode(" ".join(self.WORDS[:n]), 0.99, 15, toks)

    def close(self):
        pass


class Mic:
    """16 kHz mono rolling 30s buffer (mirrors MicrophoneCapture)."""

    def __init__(self):
        dev = sd.query_devices(kind="input")
        self.channels = int(dev["max_input_channels"])
        self.native_sr = int(dev["default_samplerate"])
        self.buf = np.zeros(0, dtype=np.float32)
        self.total = 0
        self.lock = threading.Lock()
        self.stream = sd.InputStream(
            channels=self.channels, samplerate=self.native_sr, dtype="float32", callback=self._cb
        )

    @staticmethod
    def _mono(x: np.ndarray) -> np.ndarray:
        # Only channels within 10% of the loudest channel's RMS contribute.
        if x.shape[1] == 1:
            return x[:, 0]
        e = (x ** 2).sum(axis=0)
        peak = e.max()
        if peak <= 0:
            return np.zeros(x.shape[0], dtype=np.float32)
        return x[:, e >= peak * 0.01].mean(axis=1)

    def _cb(self, indata, frames, t, status):
        m = self._mono(indata)
        if self.native_sr != SR:
            n = int(round(len(m) * SR / self.native_sr))
            m = np.interp(np.linspace(0, len(m) - 1, n), np.arange(len(m)), m).astype(np.float32)
        with self.lock:
            self.buf = np.concatenate([self.buf, m])[-SR * 30:]
            self.total += len(m)

    def snapshot(self):
        with self.lock:
            return self.buf.copy(), self.total

    def clear(self):
        with self.lock:
            self.buf = np.zeros(0, dtype=np.float32)


class FileMic:
    """Plays a recording as if it were the live mic (wall-clock paced, then
    silence), so the page can be demoed / checked without speaking."""

    def __init__(self, path: str):
        import subprocess
        import wave
        src = Path(path)
        wav = src
        if src.suffix.lower() != ".wav":
            wav = ROOT / "scripts/.debug_cache" / (src.stem + ".16k.wav")
            wav.parent.mkdir(exist_ok=True)
            subprocess.run(["afconvert", "-f", "WAVE", "-d", "LEI16@16000", "-c", "1", str(src), str(wav)], check=True)
        w = wave.open(str(wav))
        self.samples = np.frombuffer(w.readframes(w.getnframes()), dtype=np.int16).astype(np.float32) / 32768
        self.t0 = None
        self.stream = self  # start()/stop() below

    def start(self):
        self.t0 = time.time()

    def stop(self):
        pass

    def snapshot(self):
        n = int((time.time() - self.t0) * SR) if self.t0 else 0
        pad = max(0, n - len(self.samples))
        buf = np.concatenate([self.samples[:n], np.zeros(pad, dtype=np.float32)])
        return buf[-SR * 30:], n

    def clear(self):
        pass


def apply_knobs(eng: StreamingEngine, knobs: dict):
    for k, v in knobs.items():
        if k in CFG_FIELDS:
            setattr(eng.cfg, k, v)
        elif k in DECODE_DEFAULTS:
            eng.cfg.decode[k] = v


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--port", type=int, default=8765)
    ap.add_argument("--no-open", action="store_true")
    ap.add_argument("--stub", action="store_true", help="fake decoder (no model / GPU)")
    ap.add_argument("--file", help="play this recording as the mic input (any afconvert-readable audio)")
    args = ap.parse_args()

    print("stub decoder" if args.stub else "building shim + loading model...")
    decoder = StubDecoder() if args.stub else ShimDecoder()
    eng = StreamingEngine(decoder, Cfg())
    cfg = defaults()
    state = dict(status="listening", decode_ms=0, window_s=0.0, n=0, rms=0.0, log=[])
    mic = FileMic(args.file) if args.file else Mic()
    mic.stream.start()
    stop = threading.Event()

    clients: set = set()   # asyncio.Queue per SSE client (touched on the loop thread only)
    hub = dict(loop=None)

    def payload(log_entry=None, t_upd=None) -> str:
        now = time.time() * 1000
        return json.dumps(dict(
            committed=list(eng.committed), preview=list(eng.preview), t_server=now,
            engine_to_push_ms=None if t_upd is None else now - t_upd,
            pass_ms=state["decode_ms"], window_s=state["window_s"], n=state["n"],
            status=state["status"], log_entry=log_entry))

    def broadcast(log_entry=None, t_upd=None):  # loop thread
        for q in clients:
            q.put_nowait((log_entry, t_upd))

    def push(log_entry=None, t_upd=None):  # any thread
        lp = hub["loop"]
        if lp:
            lp.call_soon_threadsafe(broadcast, log_entry, t_upd)

    def loop():
        last_sig = None
        while not stop.is_set():
            samples, total = mic.snapshot()
            if len(samples):
                state["rms"] = float(np.sqrt((samples[-1600:] ** 2).mean()))
            if cfg["paused"]:
                if state["status"] != "paused":
                    state["status"] = "paused"
                    push()
                eng._last_total = total
                time.sleep(0.1)
                continue
            apply_knobs(eng, cfg)
            upd = eng.poll(samples, total)
            t_upd = time.time() * 1000
            if upd is None:
                if state["status"] != "listening":
                    state["status"] = "listening"
                    push()
                time.sleep(0.005)
                continue
            words = upd.raw.split()
            state["n"] += 1
            state["decode_ms"] = upd.ms
            state["window_s"] = min(len(samples), int(eng.cfg.window_s * SR)) / SR
            state["status"] = "decoding" + (f" (pass discarded: {upd.skipped})" if upd.skipped else "")
            entry = dict(
                id=state["n"], ms=upd.ms, words=len(words), skipped=upd.skipped, why=upd.why,
                loop=has_loop([skeleton(w) for w in words]), new=" ".join(upd.committed_new), text=upd.raw)
            state["log"].append(entry)
            del state["log"][:-150]
            push(entry, t_upd)

    threading.Thread(target=loop, daemon=True).start()

    knobs = {k: [v[0].__name__, v[1], v[2], v[3], v[4]] for k, v in KNOBS.items()}

    async def index(_): return web.Response(text=HTML, content_type="text/html")

    async def get_state(_):
        return web.json_response({**state, "committed": list(eng.committed), "preview": list(eng.preview),
                                  "cfg": cfg, "knobs": knobs,
                                  "file_t0_ms": (mic.t0 * 1000 if getattr(mic, "t0", None) else None)})

    async def set_config(req):
        for k, v in (await req.json()).items():
            if k in KNOBS:
                cfg[k] = KNOBS[k][0](v)
        return web.json_response(cfg)

    async def events(req):
        r = web.StreamResponse(headers={"Content-Type": "text/event-stream", "Cache-Control": "no-cache",
                                        "X-Accel-Buffering": "no"})
        await r.prepare(req)
        tr = req.transport
        if tr:  # no Nagle: small writes go out immediately
            sock = tr.get_extra_info("socket")
            if sock:
                import socket
                sock.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
        q = asyncio.Queue()
        clients.add(q)
        q.put_nowait((None, None))  # current state on connect
        try:
            while True:
                entry, t_upd = await q.get()
                await r.write(f"data: {payload(entry, t_upd)}\n\n".encode())
        except (ConnectionResetError, asyncio.CancelledError):
            pass
        finally:
            clients.discard(q)
        return r

    async def on_start(_):
        hub["loop"] = asyncio.get_running_loop()

    async def clear(_):
        mic.clear()
        return web.json_response({})

    async def reset_text(_):
        eng.reset()
        state["log"].clear()
        broadcast()
        return web.json_response({})

    async def reset(_):
        cfg.update(defaults())
        return web.json_response(cfg)

    async def font(_):
        if not FONT.exists():
            raise web.HTTPNotFound()
        return web.FileResponse(FONT)

    app = web.Application()
    app.on_startup.append(on_start)
    app.add_routes([web.get("/", index), web.get("/state", get_state), web.get("/events", events), web.get("/font.ttf", font),
                    web.post("/config", set_config), web.post("/clear", clear),
                    web.post("/reset_text", reset_text), web.post("/reset", reset)])
    url = f"http://localhost:{args.port}"
    print(f"open {url}  (ctrl-c to quit)")
    if not args.no_open:
        threading.Timer(0.5, lambda: webbrowser.open(url)).start()
    try:
        web.run_app(app, port=args.port, print=None)
    finally:
        # Metal asserts at process exit if the context is still alive.
        stop.set()
        mic.stream.stop()
        time.sleep(1.5)  # let an in-flight decode finish
        decoder.close()


if __name__ == "__main__":
    main()
