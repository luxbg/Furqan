// Everything below the scene: rise-in, the lit sentence, live feature pieces, privacy wave, the two devices.
(() => {
  const $ = s => document.querySelector(s);
  const calm = matchMedia('(prefers-reduced-motion: reduce)').matches;

  const rise = new IntersectionObserver(es => es.forEach(e => {
    if (e.isIntersecting) { e.target.classList.add('in'); rise.unobserve(e.target); }
  }), { rootMargin: '0px 0px -8% 0px' });
  document.querySelectorAll('[data-rise]').forEach(n => rise.observe(n));

  /* the sentence lights word by word, gold at the frontier, as the page does */
  const lit = $('.lit');
  const parts = lit.textContent.split(' ').map(w => { const s = document.createElement('span'); s.textContent = w + ' '; return s; });
  lit.replaceChildren(...parts);
  let upto = -1;
  function light() {
    const r = lit.getBoundingClientRect();
    const k = calm ? 1 : Math.min(1, Math.max(0, (innerHeight * .85 - r.top) / (r.height + innerHeight * .35)));
    const n = Math.round(k * parts.length);
    if (n === upto) return;
    upto = n;
    parts.forEach((s, i) => s.className = i >= n ? '' : i === n - 1 && n < parts.length ? 'said now' : 'said');
  }
  addEventListener('scroll', () => requestAnimationFrame(light), { passive: true });
  light();

  /* a few real lines of page 549, as word sprites */
  async function lines(host, from, to, width) {
    const doc = await source(549);
    const text = doc.getElementById('md-page-inner').getBBox();
    const k = width / text.width;
    const box = document.createElement('div');
    box.className = 'lines'; box.dir = 'ltr'; box.setAttribute('aria-hidden', 'true');
    const map = new Map();
    let height = 0;
    for (let n = from; n <= to; n++) {
      const items = [...doc.getElementById(`md-line-${String(n).padStart(2, '0')}`).children].filter(c => c.tagName === 'g').map(c => [c, pageBox(doc, c)]);
      const centre = (Math.min(...items.map(([, b]) => b.y)) + Math.max(...items.map(([, b]) => b.y + b.h))) / 2;
      const pitch = 29 * k;
      for (const [node, b] of items) {
        const s = sprite(node, b.local, { x: (b.x - text.x) * k, y: (n - from + .5) * pitch + (b.y - centre) * k, w: b.w * k, h: b.h * k }, 'w on');
        map.set(node.id, s);
        box.append(s);
      }
      height = (n - from + 1) * pitch;
    }
    box.style.cssText = `width:${width}px;height:${height}px`;
    host.append(box);
    // shrink to the card
    // fitted inside the host's padding
    const fit = ([e]) => {
      const s = Math.min(1, e.contentRect.width / width);
      box.style.transform = `scale(${s})`;
      box.style.marginBottom = -height * (1 - s) + 'px';
    };
    new ResizeObserver(fit).observe(host);
    return { map, words: [...map].filter(([id]) => id.startsWith('md-word-')) };
  }
  const id = n => `md-word-${String(n).padStart(3, '0')}`;

  (async () => {
    /* eye */
    const eye = await lines($('#demo-eye'), 3, 5, 600);
    const eyeBtn = $('#eye-btn');
    const paintEye = on => eye.words.forEach(([, s], i) => {
      s.setAttribute('class', i < 17 ? i === 16 ? 'w on gold' : 'w on' : on ? 'w on ahead' : 'w');
      s.style.transitionDelay = on && i >= 17 ? (i - 17) * 18 + 'ms' : '0ms';
    });
    eyeBtn.onclick = () => { const on = eyeBtn.getAttribute('aria-pressed') !== 'true'; eyeBtn.setAttribute('aria-pressed', on); paintEye(on); };
    paintEye(false);

    /* hint: hidden -> blurred -> plum */
    const page = await source(549);
    const row = [3, 4, 5, 6].map(n => glyph(page, id(n), 46));
    $('#demo-hint').append(...row);
    let step = 0;
    const paintHint = () => row[3].setAttribute('class', ['glyph gone', 'glyph hint blurred', 'glyph hint'][step]);
    $('#hint-btn').onclick = () => { step = (step + 1) % 3; paintHint(); };
    paintHint();

    /* page colour */
    await lines($('#demo-shade'), 3, 4, 420);
    document.querySelectorAll('.swatches button').forEach(b => b.onclick = () => {
      $('#demo-shade').dataset.shade = b.dataset.shade;
      document.querySelectorAll('.swatches button').forEach(o => o.setAttribute('aria-pressed', o === b));
    });

    /* review */
    const review = await lines($('#demo-review'), 3, 4, 560);
    const wrong = review.map.get(id(17));
    wrong.setAttribute('class', 'w on red');
    const doc = await source(549);
    $('#rc-expected').append(glyph(doc, id(17), 36, 'glyph expected'));
    $('#rc-heard').append(await heardGlyph(30));
    const btn = $('#rc-btn');
    let fixed = false;
    btn.onclick = () => {
      fixed = !fixed;
      wrong.setAttribute('class', fixed ? 'w on fixed-ok' : 'w on red');
      $('#rc-tag').textContent = fixed ? (AR ? 'عُدّت صحيحة' : 'Marked correct') : STR.wrong;
      $('#rc-tag').classList.toggle('ok', fixed);
      btn.textContent = fixed ? (AR ? 'تراجع' : 'Undo') : (AR ? 'قلتها صحيحة' : 'I said it right');
      btn.classList.toggle('good', !fixed);
    };

    /* history */
    const h = $('#demo-history');
    const T = AR ? ['الأيام المتتالية', '٤ أيام', 'متوسط الدقة', 'الأجزاء المسمّعة', 'أكثر ما تخطئ فيه']
                 : ['Streak', '4 days', 'Average accuracy', 'Juz recited', 'Words you miss most'];
    h.innerHTML = `
      <div class="tile"><span>${T[0]}</span><strong class="gold">${T[1]}</strong><div class="dots">${Array.from({ length: 35 }, (_, i) => `<i class="${i > 30 ? 'yes' : ''}" style="--d:${i}"></i>`).join('')}</div></div>
      <div class="tile chart"><span>${T[2]}</span><strong class="green">90%</strong>
        <svg viewBox="0 0 300 100" preserveAspectRatio="none" aria-hidden="true"><path class="area" d="M0 25L100 50L200 100L300 20V100H0Z"/><path class="line" pathLength="1" d="M0 25L100 50L200 96L300 20"/></svg></div>
      <div class="tile juz"><span>${T[3]}</span><div class="bar30">${Array.from({ length: 30 }, (_, i) => `<i class="${i === 0 || i === 27 ? 'yes' : ''}"></i>`).join('')}</div></div>
      <div class="tile missed"><span>${T[4]}</span><div></div></div>`;
    [[17, 3], [37, 2], [12, 2]].forEach(([n, times]) => {
      const m = document.createElement('figure');
      m.append(glyph(doc, id(n), 34), Object.assign(document.createElement('figcaption'), { textContent: '×' + times }));
      h.querySelector('.missed div').append(m);
    });

    /* both languages of the bar */
    for (const [lang, done, mistake] of [['en', 'Done', 'mistake'], ['ar', 'تم', 'خطأ']]) {
      const p = makeBar().el.querySelector('.rec');
      p.classList.remove('off');
      p.lang = lang; p.dir = lang === 'ar' ? 'rtl' : 'ltr';
      p.querySelector('.score').textContent = '97%';
      p.querySelector('.score').style.color = '#7fc08a';
      p.querySelector('.count b').textContent = '1';
      p.querySelector('.count b').className = 'some';
      p.querySelector('.count div').textContent = mistake;
      p.querySelector('.label').textContent = done;
      $('#demo-lang').append(p);
    }
  })();

  /* privacy: the voice runs round inside the box and never leaves it */
  const canvas = $('#vault-wave'), c = canvas.getContext('2d');
  let visible = false;
  function vault(now) {
    const d = Math.min(2, devicePixelRatio || 1), w = canvas.clientWidth, hh = canvas.clientHeight;
    if (canvas.width !== Math.round(w * d)) { canvas.width = w * d; canvas.height = hh * d; }
    c.setTransform(d, 0, 0, d, 0, 0);
    c.clearRect(0, 0, w, hh);
    const P = window.SESSION.peaks, n = Math.floor(w / 8), shift = calm ? 120 : now / 90;
    c.fillStyle = '#c9a24a';
    c.beginPath();
    for (let i = 0; i < n; i++) {
      const edge = Math.sin(Math.PI * i / n);
      const a = P[Math.floor(i + shift) % P.length] * edge ** 1.5;
      const len = Math.max(3, a * hh * .9);
      c.roundRect(i * 8 + 2, (hh - len) / 2, 3, len, 1.5);
    }
    c.fill();
    if (visible && !calm) requestAnimationFrame(vault);
  }
  new IntersectionObserver(([e]) => {
    const was = visible;
    visible = e.isIntersecting;
    if (visible && !was) requestAnimationFrame(vault);
  }).observe(canvas);

  /* the two devices, built when they come near */
  const duo = $('.duo');
  const near = new IntersectionObserver(async ([e]) => {
    if (!e.isIntersecting) return;
    near.disconnect();
    const S = window.SESSION;
    const mac = await makeDevice('mac', $('.mac-slot'), S);
    const phone = await makeDevice('phone', $('.phone-slot'), S);
    show(mac, 52, 'after');
    mac.bar.set('after', ...tally(52));
    show(phone, 31, 'rec');
    phone.bar.set('rec', ...tally(31));
    const fit = () => {
      for (const [device, slot] of [[mac, $('.mac-slot')], [phone, $('.phone-slot')]]) {
        const k = slot.clientWidth / device.size.w;
        device.el.style.transform = `scale(${k})`;
        slot.style.height = device.size.h * k + 'px';
      }
    };
    new ResizeObserver(fit).observe(duo);
    fit();
    duo.classList.add('in');
  }, { rootMargin: '100% 0px' });
  near.observe(duo);

  $('#join').onclick = () => $('#notice').textContent = AR ? 'سيُفتح التسجيل قريبًا.' : 'Sign-up is not open yet. It will be here soon.';
})();
