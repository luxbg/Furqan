// Scroll drives the clip time of a real session replayed through the app engine (data.js).
// Smoothness: progress eases towards the scroll position each frame, geometry is read only on load and resize, and a
// frame writes nothing but transform, opacity, class names and the wave canvas.
const $ = s => document.querySelector(s);
const clamp = (v, a = 0, b = 1) => Math.min(b, Math.max(a, v));
const mix = (a, b, k) => a + (b - a) * k;
const ease = k => { k = clamp(k); return k * k * k * (k * (6 * k - 15) + 10); };
const span = (p, a, b) => ease((p - a) / (b - a));
const still = matchMedia('(prefers-reduced-motion: reduce)').matches;
const narrow = matchMedia('(max-width: 700px)');
const S = window.SESSION, M = S.mistake;
const params = new URLSearchParams(location.search);
const pin = params.has('at') ? +params.get('at') : null;  // ?at=0.4 holds one moment (review pictures)

/* ---------- scroll -> clip time, as a smooth monotone curve ---------- */
const KEYS = [[0, 0], [.15, 0], [.19, 4.2], [.34, 10.6], [.40, 11.5], [.54, 12.7], [.65, 16.1], [.70, 17.3], [.74, 19], [.89, 51.5], [1, 52]];
const slopes = (() => {
  const d = KEYS.slice(1).map(([x, y], i) => (y - KEYS[i][1]) / (x - KEYS[i][0]));
  return KEYS.map((_, i) => { const a = d[i - 1] ?? d[i], b = d[i] ?? d[i - 1]; return a * b <= 0 ? 0 : 2 * a * b / (a + b); });
})();
function timeAt(p) {
  let i = 1;
  while (i < KEYS.length - 1 && p > KEYS[i][0]) i++;
  const [x0, y0] = KEYS[i - 1], [x1, y1] = KEYS[i], h = x1 - x0, u = clamp((p - x0) / h);
  return y0 * (2 * u ** 3 - 3 * u * u + 1) + h * slopes[i - 1] * (u ** 3 - 2 * u * u + u) +
    y1 * (-2 * u ** 3 + 3 * u * u) + h * slopes[i] * (u ** 3 - u * u);
}
const BACK = [[12.9, 9], [13.5, 10], [14.7, 11], [15.9, 12]];  // words said again: the gold highlight goes back with the voice

/* one moment of the session, painted on a device */
function show(device, t, mode) {
  const rec = mode === 'rec';
  let current = -1;
  for (let k = 0; k < S.words.length; k++) if (S.words[k].t <= t) current = k;
  if (rec && t >= M.again && t < M.fixed) current = BACK.reduce((c, [at, k]) => at <= t ? k : c, -1);
  let batch = 0;
  S.words.forEach((w, k) => {
    let cls = !rec || w.t <= t ? 'w on' : 'w';
    if (rec && k === current && k !== M.word) cls += ' gold';
    if (k === M.word && mode !== 'idle') {
      if (mode === 'after' || t >= M.fixed) cls = 'w on red';
      else if (t >= M.flag) cls = 'w';
    }
    let delay = 0;
    if (rec && w.t > t - .4 && w.t <= t) delay = 45 * batch++;
    w.ids.forEach(id => device.paint(id, cls, delay));
  });
  device.rest(!rec);
  device.underline(rec && t >= M.flag && t < M.fixed);
}
function tally(t) {
  const mistakes = t >= M.counted ? 1 : 0;
  const clean = S.words.reduce((n, w, k) => n + (k !== M.word && w.t <= t), 0);
  const attempted = clean + mistakes;
  return [attempted ? Math.round(100 * clean / attempted) : 100, mistakes];  // rounded, as the app does
}

/* ---------- the wave: the real peaks, travelling right like the page reads ---------- */
const wave = $('#wave'), wx = wave.getContext('2d');
const threads = $('#threads'), tx = threads.getContext('2d');
let G = {};  // geometry, read on load and resize only
function sizeCanvas(c) {
  const d = Math.min(2, devicePixelRatio || 1), w = c.clientWidth, h = c.clientHeight;
  c.width = Math.round(w * d); c.height = Math.round(h * d);
  c.getContext('2d').setTransform(d, 0, 0, d, 0, 0);
  return { w, h };
}
function drawWave(t, now, listening) {
  const { w, h } = G.wave;
  wx.clearRect(0, 0, w, h);
  const gap = narrow.matches ? 7 : 9, per = 1 / S.peaksPerSecond, pxs = gap / per / 1.6, step = gap / 1.6;
  const mid = h * .56, cx = w / 2, shift = t / per;
  const first = Math.floor(shift - cx / step) - 1, last = Math.ceil(shift + cx / step) + 1;
  const groups = new Map();
  for (let i = first; i <= last; i++) {
    if (((i % 2) + 2) % 2 && gap < 8) continue;
    const at = i * per, x = cx - (at - t) * pxs;  // future on the left, heard on the right
    let a = S.peaks[((i % S.peaks.length) + S.peaks.length) % S.peaks.length] || .02;
    if (!listening) a = a * .5 + .05 * Math.sin(now / 800 + i * .35);
    const len = Math.max(3, Math.abs(a) * h * (.52 + .3 * Math.exp(-(((x - cx) / 90) ** 2))));
    const slip = listening && at <= t && at > M.flag - .25 && at < M.flag + .95;
    const colour = slip ? '#e5534b' : !listening ? '#c9a24a' : at <= t ? '#f2efe8' : '#5d5b56';
    if (!groups.has(colour)) groups.set(colour, new Path2D());
    groups.get(colour).roundRect(x - 1.6, mid - len / 2, 3.2, len, 1.6);
  }
  wx.globalAlpha = listening ? .95 : .45;
  for (const [colour, path] of groups) { wx.fillStyle = colour; wx.fill(path); }
  wx.globalAlpha = 1;
  // fade both ends
  wx.globalCompositeOperation = 'destination-in';
  wx.fillStyle = G.fade; wx.fillRect(0, 0, w, h);
  wx.globalCompositeOperation = 'source-over';
}

/* a thread of light from the voice to the word it became */
let comets = [], cam = { s: 1, x: 0, y: 0 }, dirty = false;
function spawn(device, k) {
  if (still) return;
  comets.push({ born: performance.now(), to: device.rects.get(S.words[k].ids.at(-1)), red: k === M.word });
  if (comets.length > 6) comets.shift();
}
function drawThreads(now, device) {
  comets = comets.filter(c => now - c.born < 800);
  if (!comets.length && !dirty) return;
  const { w, h } = G.threads;
  tx.clearRect(0, 0, w, h);
  dirty = comets.length > 0;
  const from = { x: w / 2, y: h - G.wave.h * .9 };
  tx.globalCompositeOperation = 'lighter';
  tx.lineCap = 'round';
  for (const c of comets) {
    const k = (now - c.born) / 800;
    const to = { x: w / 2 + cam.x + (c.to.x + c.to.w / 2 - device.size.w / 2) * cam.s, y: h / 2 + cam.y + (c.to.y + c.to.h / 2 - device.size.h / 2) * cam.s };
    const q = { x: mix(from.x, to.x, .12), y: mix(from.y, to.y, .86) };
    const at = u => [(1 - u) ** 2 * from.x + 2 * u * (1 - u) * q.x + u * u * to.x, (1 - u) ** 2 * from.y + 2 * u * (1 - u) * q.y + u * u * to.y];
    const head = ease(k * 1.4), tail = ease(k * 1.4 - .4);
    for (let j = 0; j < 16; j++) {
      tx.strokeStyle = c.red ? `rgba(229,83,75,${j / 16})` : `rgba(255,201,74,${.7 * j / 16})`;
      tx.lineWidth = .5 + 2.5 * j / 16;
      tx.beginPath(); tx.moveTo(...at(mix(tail, head, j / 16))); tx.lineTo(...at(mix(tail, head, (j + 1) / 16))); tx.stroke();
    }
  }
  tx.globalCompositeOperation = 'source-over';
}

/* ---------- the camera and the frame loop ---------- */
const scene = $('#scene'), stage = $('.stage'), slot = $('.device-slot'), intro = $('.intro'), playhead = $('.playhead');
const slipGlow = $('.aura.slip'), cursor = $('#cursor');
const captions = [...document.querySelectorAll('.captions li')];
let restAt = 0;
let device, p = null, then = 0, lastCount = 0, sawSlip = false, written = {}, running = false;
const set = (node, key, prop, value) => { if (written[key] !== value) { written[key] = value; node.style[prop] = value; } };

function measure() {
  G = {
    top: scene.offsetTop, range: scene.offsetHeight - stage.offsetHeight,
    vw: stage.clientWidth, vh: stage.clientHeight,
    wave: sizeCanvas(wave), threads: sizeCanvas(threads),
    below: intro.offsetTop + intro.offsetHeight + 14,  // where the page starts on load
  };
  const g = wx.createLinearGradient(0, 0, G.wave.w, 0);
  g.addColorStop(0, 'rgba(0,0,0,0)'); g.addColorStop(.16, '#000'); g.addColorStop(.84, '#000'); g.addColorStop(1, 'rgba(0,0,0,0)');
  G.fade = g;
  written = {};
}

function frame(now) {
  const dt = Math.min(64, now - then || 16.7);
  then = now;
  const to = pin ?? clamp((scrollY - G.top) / G.range);
  p = p === null || pin !== null ? to : p + (to - p) * (1 - Math.exp(-dt / 140));  // wheel notches glide instead of jumping
  if (Math.abs(to - p) < .00005) p = to;
  const t = timeAt(p), mode = p < .14 ? 'idle' : p < .91 ? 'rec' : 'after';
  const phone = narrow.matches;
  const { w: dw, h: dh } = device.size;

  // fitted between the captions and the wave strip; on load it sits under the headline, flat, top of the page whole
  const side = phone ? 56 : 80, top = phone ? 142 : 126, floor = G.vh - G.wave.h - 6;
  const wide = (G.vw - side) / dw, base = Math.min(wide, (floor - top) / dh);
  const first = Math.max(base, Math.min(wide, (floor - G.below) / (dh * .72)));
  const arrive = span(p, .005, .15);
  // on the iPhone the card is a bottom sheet: pull back while it is up, then go in again for the correction
  const zoom = phone ? span(p, .335, .40) * (1 - span(p, .425, .46)) + span(p, .545, .59) * (1 - span(p, .70, .79))
    : span(p, .335, .43) * (1 - span(p, .70, .79));
  // close in, anchored at the top: the page keeps its first lines, the iPhone its line width, the Mac its whole bar
  const zs = phone ? Math.min(base * 1.55, (G.vw - 8) / 376) : (floor - top) / 600;
  const word = device.at;
  const s = mix(mix(first, base, arrive), zs, zoom);
  const x = phone ? 0 : mix(0, -(word.x + word.w / 2 - dw / 2) * zs, zoom);
  const rest = mix(G.below + dh * first / 2, (top + floor) / 2, arrive) - G.vh / 2;
  const y = mix(rest, top + dh * zs / 2 - G.vh / 2, zoom);
  cam = { s, x, y };
  // composited while it moves (no re-raster per frame), released at rest so the glyphs sharpen again
  if (Math.abs(to - p) > .0002) restAt = now + 450;
  set(device.el, 'wc', 'willChange', now < restAt ? 'transform' : 'auto');
  set(device.el, 'cam', 'transform', `translate3d(${x.toFixed(2)}px,${y.toFixed(2)}px,0) scale(${s.toFixed(4)})`);

  const gone = span(p, .01, .095);
  set(intro, 'io', 'opacity', (1 - gone).toFixed(3));
  set(intro, 'it', 'transform', `translate3d(0,${(-100 * gone).toFixed(1)}px,0)`);
  set(intro, 'iv', 'visibility', gone === 1 ? 'hidden' : 'visible');
  captions.forEach(li => li.classList.toggle('on', p >= +li.dataset.from && p < +li.dataset.to));

  show(device, t, mode);
  const [percent, mistakes] = tally(mode === 'after' ? 99 : p >= .43 ? Math.max(t, M.counted) : t);
  device.bar.set(mode, percent, mistakes, p > .122 && p < .14 ? 'mic' : p > .895 && p < .91 ? 'done' : '');

  const tapped = p >= .445 && p < .55;
  device.pop.classList.toggle('show', tapped);
  if (!phone) {
    const reach = span(p, .395, .435);
    set(cursor, 'co', 'opacity', p >= .395 && p < .55 ? '1' : '0');
    set(cursor, 'ct', 'transform', `translate3d(${(word.x + word.w / 2 + 130 * (1 - reach)).toFixed(1)}px,${(word.y + word.h * .8 + 150 * (1 - reach)).toFixed(1)}px,0) scale(${p >= .437 && p < .448 ? .85 : 1})`);
  }
  slipGlow.classList.toggle('on', mode === 'rec' && t >= M.flag && t < M.fixed);
  playhead.classList.toggle('on', mode === 'rec');

  const count = S.words.reduce((n, w) => n + (w.t <= t), 0);
  if (mode === 'rec' && count > lastCount) for (let k = Math.max(lastCount, count - 2); k < count; k++) if (k !== M.word) spawn(device, k);
  if (mode === 'rec' && sawSlip && t >= M.fixed) { spawn(device, M.word); sawSlip = false; }
  if (t >= M.flag && t < M.fixed) sawSlip = true;
  lastCount = count;

  drawWave(mode === 'idle' ? now / 2600 : t, now, mode !== 'idle');
  drawThreads(now, device);
  if (running) requestAnimationFrame(frame);
}

/* only animate while the scene is on screen */
function watch() {
  new IntersectionObserver(([e]) => {
    const was = running;
    running = e.isIntersecting;
    if (running && !was) { then = 0; requestAnimationFrame(frame); }
  }).observe(scene);
}

async function build() {
  const kind = narrow.matches ? 'phone' : 'mac';
  slot.replaceChildren();
  const d = await makeDevice(kind, slot, S);
  if (kind === 'mac') d.el.querySelector('.screen').append(cursor);
  d.el.style.margin = `${-d.size.h / 2}px 0 0 ${-d.size.w / 2}px`;
  return d;
}

(async () => {
  document.documentElement.classList.toggle('still', still);
  if (still) {
    // no scrubbing: the page at the slip with its card, and the steps as a list
    const d = await build();
    show(d, 12.4, 'rec');
    d.bar.set('rec', ...tally(M.counted));
    if (narrow.matches) d.pop.classList.add('show');  // on the Mac the card would cover the surah banner
    const fit = () => {
      const k = Math.min(1, (slot.clientWidth - 24) / d.size.w);
      d.el.style.margin = `0 0 0 ${-d.size.w / 2}px`;
      d.el.style.transform = `scale(${k})`;
      slot.style.height = d.size.h * k + 'px';
      measure(); drawWave(12.4, 0, true);
    };
    addEventListener('resize', fit);
    fit();
  } else {
    device = await build();
    measure();
    addEventListener('resize', measure);
    narrow.addEventListener('change', async () => { running = false; device = await build(); measure(); running = true; requestAnimationFrame(frame); });
    watch();
  }
  document.body.classList.add('ready');
})();
