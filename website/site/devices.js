// Mac window and iPhone, twins of the app. Every Quran word is its own small SVG copied from the app's page art, so a
// reveal is one opacity/transform change on one layer and the page underneath never repaints while scrolling.
const NS = 'http://www.w3.org/2000/svg';
const AR = new URLSearchParams(location.search).get('lang') === 'ar';
const STR = AR
  ? { done: 'تم', mistakes: n => n ? 'خطأ' : 'أخطاء', review: 'استمع وراجع', wrong: 'كلمة خاطئة', said: 'قلتَ' }
  : { done: 'Done', mistakes: n => n === 1 ? 'mistake' : 'mistakes', review: 'Hear and review', wrong: 'Wrong word', said: 'You said' };

const el = (tag, cls, html) => { const e = document.createElement(tag); if (cls) e.className = cls; if (html) e.innerHTML = html; return e; };

/* ---------- page sources: the app's page HTML, loaded once, off screen ---------- */
const sources = {};
function source(page) {
  return sources[page] ??= new Promise(done => {
    const f = el('iframe', 'source-frame');
    f.src = `assets/app-pages/${page}.html`;
    f.setAttribute('aria-hidden', 'true'); f.tabIndex = -1;
    f.onload = () => done(f.contentDocument);
    document.body.append(f);
  });
}
/* an element's box in page units, line spacing included */
function pageBox(doc, node) {
  const b = node.getBBox();
  const m = doc.getElementById('md-page-inner').getCTM().inverse().multiply(node.getCTM());
  const p = new DOMPoint(b.x, b.y).matrixTransform(m), q = new DOMPoint(b.x + b.width, b.y + b.height).matrixTransform(m);
  return { x: p.x, y: p.y, w: q.x - p.x, h: q.y - p.y, local: b };
}
/* one glyph group as an absolutely placed SVG */
function sprite(node, box, rect, cls = 'w') {
  const s = document.createElementNS(NS, 'svg');
  s.setAttribute('class', cls);
  s.setAttribute('viewBox', `${box.x} ${box.y} ${box.width} ${box.height}`);
  s.setAttribute('preserveAspectRatio', 'none');
  s.setAttribute('aria-hidden', 'true');
  s.style.cssText = `left:${rect.x}px;top:${rect.y}px;width:${rect.w}px;height:${rect.h}px`;
  for (const child of node.children) s.append(document.importNode(child, true));
  s.querySelectorAll('[id]').forEach(n => n.removeAttribute('id'));
  return s;
}
/* a word on its own, for cards: sized by height */
function glyph(doc, id, height, cls = 'glyph') {
  const node = doc.getElementById(id), b = node.getBBox(), pad = .6;
  const box = { x: b.x - pad, y: b.y - pad, width: b.width + 2 * pad, height: b.height + 2 * pad };
  const s = sprite(node, box, { x: 0, y: 0, w: height * box.width / box.height, h: height }, cls);
  s.style.left = s.style.top = '';
  return s;
}

/* ---------- the bar ---------- */
const svg = d => `<svg viewBox="0 0 24 24" aria-hidden="true"><path d="${d}"/></svg>`;
const ICON = {
  history: 'M3 12A9 9 0 1 0 12 3Q8.2 3.5 5.26 5.74L3 8M3 3v5h5M12 7v5l4 2',
  mic: 'M12 3a3 3 0 0 1 3 3v6a3 3 0 0 1-6 0V6a3 3 0 0 1 3-3ZM5.5 11a6.5 6.5 0 0 0 13 0M12 17.5V21',
  gear: 'M12 8.6a3.4 3.4 0 1 0 .01 0ZM10.3 2.8h3.4l.5 2.4 1.6.9 2.3-.8 1.7 2.9-1.8 1.6v1.9l1.8 1.6-1.7 2.9-2.3-.8-1.6.9-.5 2.4h-3.4l-.5-2.4-1.6-.9-2.3.8-1.7-2.9 1.8-1.6v-1.9L4.2 9.2l1.7-2.9 2.3.8 1.6-.9Z',
  eyeSlash: 'M2.5 12C5 7 8.5 5 12 5s7 2 9.5 7c-2.5 5-6 7-9.5 7s-7-2-9.5-7ZM12 9a3 3 0 1 0 .01 0ZM4 3.5l16 17',
  check: 'M6 12.5l4.2 4.1L18 8', x: 'M6.5 6.5l11 11M17.5 6.5l-11 11', play: 'M8 5l11 7-11 7Z',
};
function makeBar() {
  const bar = el('div', 'bar');
  bar.dir = AR ? 'rtl' : 'ltr';
  bar.setAttribute('aria-hidden', 'true');
  const idle = `<div class="idle"><span class="round">${svg(ICON.history)}</span><span class="round mic">${svg(ICON.mic)}</span><span class="round">${svg(ICON.gear)}</span></div>`;
  const score = '<div class="score"></div><div class="count"><b></b><div></div></div>';
  bar.innerHTML = idle +
    `<div class="pill rec off">${score}<span class="round eye">${svg(ICON.eyeSlash)}</span><span class="round done">${svg(ICON.check)}</span><span class="label">${STR.done}</span></div>` +
    `<div class="after off"><div class="pill">${score}<div class="review">${STR.review}</div><span class="round eye">${svg(ICON.x)}</span></div>${idle}</div>`;
  const [rest, rec, after] = bar.children;
  let shown = '';
  return {
    el: bar,
    set(mode, percent = 100, mistakes = 0, pressed = '') {
      const key = [mode, percent, mistakes, pressed].join();
      if (key === shown) return;
      shown = key;
      rest.classList.toggle('off', mode !== 'idle');
      rec.classList.toggle('off', mode !== 'rec');
      after.classList.toggle('off', mode !== 'after');
      rest.querySelector('.mic').classList.toggle('press', pressed === 'mic');
      rec.querySelector('.done').classList.toggle('press', pressed === 'done');
      const k = Math.min(1, Math.max(0, (100 - percent) / 20));
      const rgb = [127, 192, 138].map((g, i) => Math.round(g + ([239, 123, 111][i] - g) * k));
      bar.querySelectorAll('.score').forEach(s => { s.textContent = percent + '%'; s.style.color = `rgb(${rgb})`; });
      bar.querySelectorAll('.count').forEach(c => {
        const n = c.firstChild;
        if (n.textContent !== String(mistakes)) { n.textContent = mistakes; n.className = mistakes ? 'some' : ''; }
        c.lastChild.textContent = STR.mistakes(mistakes);
      });
    },
  };
}

/* ---------- a device ---------- */
// kind 'mac' (1440x900 pt window, two-page spread) or 'phone' (390x844 pt). Resolves once its words are placed.
async function makeDevice(kind, host, session) {
  const phone = kind === 'phone';
  const size = phone ? { w: 390, h: 844 } : { w: 1440, h: 900 };
  const root = el('div', `device ${kind}`);
  root.dir = 'ltr';
  const screen = el('div', 'screen');
  root.append(screen);
  host.append(root);

  const words = new Map();   // glyph id -> sprite on page 549
  const rects = new Map();   // glyph id -> its rect in device pt
  const rest = [];           // whole layers that only show or hide: words not in the session
  const recited = new Set(session.words.flatMap(w => w.ids));

  if (phone) {
    const doc = await source(549);
    const left = el('div', 'layer'), others = el('div', 'layer rest');
    rest.push(others);
    const lines = [...doc.querySelectorAll('.source g[id^="md-line-"]')];
    const text = doc.getElementById('md-page-inner').getBBox();
    const k = 376 / text.width, x0 = 7, top = 106, pitch = (770 - top) / (lines.length - 1);
    lines.forEach((line, i) => {
      // the surah name's ornament is a nested <svg>: placed by its own x/y/width/height, behind the name
      const band = line.querySelector(':scope > svg');
      const items = [...line.children].filter(n => n.tagName === 'g').map(n => [n, pageBox(doc, n)]);
      if (!items.length) return;
      if (band) {
        const [bx, by, bw, bh] = ['x', 'y', 'width', 'height'].map(a => +band.getAttribute(a));
        const m = doc.getElementById('md-page-inner').getCTM().inverse().multiply(line.getCTM());
        const mid = (Math.min(...items.map(([, b]) => b.y)) + Math.max(...items.map(([, b]) => b.y + b.h))) / 2;
        const s = sprite({ children: [band] }, { x: bx, y: by, width: bw, height: bh }, { x: x0 + (bx + m.e - text.x) * k, y: top + i * pitch + (by + m.f - mid) * k, w: bw * k, h: bh * k }, 'w on fixed');
        left.append(s);
      }
      const centre = (Math.min(...items.map(([, b]) => b.y)) + Math.max(...items.map(([, b]) => b.y + b.h))) / 2;
      for (const [node, b] of items) {
        const rect = { x: x0 + (b.x - text.x) * k, y: top + i * pitch + (b.y - centre) * k, w: b.w * k, h: b.h * k };
        const isWord = node.id.startsWith('md-word-');
        const s = sprite(node, b.local, rect, isWord ? 'w on' : 'w on fixed');
        if (recited.has(node.id)) words.set(node.id, s);
        (isWord && !recited.has(node.id) ? others : left).append(s);
        rects.set(node.id, rect);
      }
    });
    for (const [id, cx, cy, h] of [['md-non-quranic-header-surah-name', 74, 25, 15], ['md-non-quranic-header-juz-name', 316, 25, 17], ['md-non-quranic-page-number', 195, 806, 13]]) {
      const node = doc.getElementById(id), b = node.getBBox(), w = h * b.width / b.height;
      left.append(sprite(node, b, { x: cx - w / 2, y: cy - h / 2, w, h }, 'w on fixed'));
    }
    screen.append(left, others, el('div', 'island'), el('div', 'clock', '<span>9:41</span>'), el('div', 'home'));
  } else {
    screen.append(el('div', 'lights', '<i></i><i></i><i></i>'));
    const spread = el('div', 'spread');
    screen.append(spread);
    // both leaves go in before either is measured: a lone leaf would be twice as wide
    const leaves = [550, 549].map(page => {
      const leaf = el('div', 'leaf'), f = el('iframe');
      f.src = `assets/app-pages/${page}.html`;
      f.title = `Mushaf page ${page}`; f.tabIndex = -1; f.scrolling = 'no';
      const loaded = new Promise(done => f.onload = done);
      leaf.append(f); spread.append(leaf);
      return { page, leaf, f, loaded };
    });
    for (const { page, leaf, f, loaded } of leaves) {
      await loaded;
      const w = f.contentWindow, doc = f.contentDocument;
      const groups = [...doc.querySelectorAll('.source g[id^="md-word-"]')];
      w.setWordStates(Object.fromEntries(groups.map(g => [g.id, 1])));  // the art underneath stays wordless for good
      const crop = doc.getElementById('crop-content').getScreenCTM();
      const inner = doc.getElementById('md-page-inner').getCTM().inverse();
      const others = el('div', 'layer rest'), mine = el('div', 'layer');
      for (const g of groups) {
        const b = g.getBBox();
        const r = w.__clientRect(g.id, crop, inner.multiply(g.getCTM()), b);
        const s = sprite(g, b, r, 'w on');
        const ours = page === 549 && recited.has(g.id);
        (ours ? mine : others).append(s);
        if (page === 549) {
          words.set(g.id, s);
          rects.set(g.id, { x: r.x + leaf.offsetLeft + spread.offsetLeft, y: r.y + leaf.offsetTop + spread.offsetTop, w: r.w, h: r.h, local: r, leaf });
        }
      }
      rest.push(others);
      leaf.append(others, mine);
    }
  }

  const bar = makeBar();
  screen.append(bar.el);

  // the red line under a hidden wrong word
  const wrong = session.words[session.mistake.word].ids.at(-1);
  const at = rects.get(wrong);
  const line = el('i', 'underline');
  const lr = at.local ?? at;
  line.style.cssText = `left:${lr.x}px;top:${lr.y + lr.h + 2}px;width:${lr.w}px`;
  (at.leaf ?? screen).append(line);

  const pop = el('div', phone ? 'popover sheet' : 'popover');
  pop.dir = AR ? 'rtl' : 'ltr';
  pop.setAttribute('aria-hidden', 'true');
  const doc = await source(549);
  pop.append(el('div', 'p-title', STR.wrong), glyph(doc, wrong, 44, 'glyph expected'));
  const said = el('div', 'p-said', `<span>${STR.said}</span>`);
  said.append(await heardGlyph(30));
  pop.append(said);
  if (!phone) { pop.style.left = at.x + at.w / 2 + 'px'; pop.style.top = at.y - 12 + 'px'; }
  screen.append(pop);

  /* word states */
  const last = new Map();
  function paint(id, cls, delay = 0) {
    const s = words.get(id);
    if (!s || last.get(id) === cls) return;
    last.set(id, cls);
    s.style.transitionDelay = delay + 'ms';
    s.setAttribute('class', cls);
  }
  let others = true, lined = false;
  return {
    el: root, size, bar, pop, at, rects,
    paint, rest(on) { if (on !== others) { others = on; rest.forEach(r => r.classList.toggle('off', !on)); } },
    underline(on) { if (on !== lined) { lined = on; line.classList.toggle('on', on); } },
  };
}

let heard;
async function heardGlyph(height) {
  heard ??= fetch('glyphs/heard.g').then(r => r.text());
  const doc = new DOMParser().parseFromString(`<svg xmlns="${NS}">${await heard}</svg>`, 'image/svg+xml');
  const holder = el('div', 'measure');
  const s = document.createElementNS(NS, 'svg');
  const g = document.importNode(doc.documentElement.firstElementChild, true);
  g.removeAttribute('id');
  s.append(g); holder.append(s); document.body.append(holder);
  const b = g.getBBox();
  holder.remove();
  s.setAttribute('class', 'glyph heard');
  s.setAttribute('viewBox', `${b.x - .6} ${b.y - .6} ${b.width + 1.2} ${b.height + 1.2}`);
  s.style.cssText = `height:${height}px;width:${height * (b.width + 1.2) / (b.height + 1.2)}px`;
  return s;
}
