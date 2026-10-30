#!/usr/bin/env python3
"""Insert the recolored surah-name band behind the name glyphs of every
MushafPages/*.svg surah-name line. Idempotent (marker comments).

    python3 -I scripts/surah_frame/inject.py [pages_dir]
"""
import re, sys
from pathlib import Path

HERE = Path(__file__).parent
sys.path.insert(0, str(HERE))
from build_frame import build, FRAME_W, FRAME_H, MARKER_RING, MARKER_NUMBER

NAME_FRAC = 0.32       # name width / band width, keeps the name inside the cartouche
HEIGHT = 26.0          # band height in page units (line pitch is ~30)
BEGIN, END = '<!--sf-begin-->', '<!--sf-end-->'


def bbox_of(seg):
    """Control-point bbox of every path d="..." in a markup fragment."""
    xs, ys = [], []
    for m in re.finditer(r'\sd="([^"]+)"', seg):
        toks = re.findall(r'[MmCcLlHhVvSsQqZz]|-?\d*\.?\d+(?:e-?\d+)?', m.group(1))
        x = y = sx = sy = 0.0
        cmd, i = None, 0
        while i < len(toks):
            if toks[i].isalpha():
                cmd = toks[i]; i += 1
            if cmd in 'Zz':
                x, y = sx, sy; continue
            rel, c = cmd.islower(), cmd.upper()
            if c in 'HV':
                v = float(toks[i]); i += 1
                if c == 'H': x = x + v if rel else v
                else: y = y + v if rel else v
            else:
                n = {'M': 1, 'L': 1, 'C': 3, 'S': 2, 'Q': 2}[c]
                for k in range(n):
                    a, b = float(toks[i]), float(toks[i + 1]); i += 2
                    px, py = (x + a, y + b) if rel else (a, b)
                    xs.append(px); ys.append(py)
                    if k == n - 1: x, y = px, py
                if c == 'M':
                    sx, sy = x, y; cmd = 'l' if rel else 'L'
                continue
            xs.append(x); ys.append(y)
    return (min(xs), min(ys), max(xs), max(ys)) if xs else None


LINE_RE = re.compile(r'<g id="md-line-(\d+)"([^>]*)data-type="([^"]+)"([^>]*)>')


MARK_RE = re.compile(r'<g id="md-(ornament|number)-(\d+-\d+)"(?: fill="[^"]*")?>')


def style_markers(svg):
    """Ayah-end markers: ring in stone, number in gold (fill attr on the group)."""
    return MARK_RE.sub(lambda m: '<g id="md-%s-%s" fill="%s">' % (
        m.group(1), m.group(2), MARKER_RING if m.group(1) == 'ornament' else MARKER_NUMBER), svg)


def inject(svg, body):
    svg = style_markers(svg)
    svg = re.sub(re.escape(BEGIN) + '.*?' + re.escape(END), '', svg, flags=re.S)
    matches = list(LINE_RE.finditer(svg))
    segs = []
    for i, m in enumerate(matches):
        end = matches[i + 1].start() if i + 1 < len(matches) else len(svg)
        segs.append((m, svg[m.end():end]))
    # text extent of the page (x only; lines are anchored by their own data)
    tx0, tx1 = 1e9, -1e9
    for m, seg in segs:
        if m.group(3) in ('text', 'bismillah'):
            b = bbox_of(seg)
            if b: tx0, tx1 = min(tx0, b[0]), max(tx1, b[2])
    out, last = [], 0
    for m, seg in segs:
        if m.group(3) != 'surah-name':
            continue
        b = bbox_of(seg)
        if not b or tx1 < tx0:
            continue
        cx, cy = (b[0] + b[2]) / 2, (b[1] + b[3]) / 2
        wf = max(tx1 - tx0, (b[2] - b[0]) / NAME_FRAC)
        sy = HEIGHT / FRAME_H
        sx = wf / FRAME_W
        # nested <svg> viewport rather than a transform on a group: keeps
        # the band's getBBox exactly its drawn rectangle (page crop uses it)
        frag = BEGIN + ('<svg id="md-surah-frame" x="%.2f" y="%.2f" width="%.2f" height="%.2f" '
                        'viewBox="0 0 %.4f %.4f" preserveAspectRatio="none">') % (
            cx - wf / 2, cy - HEIGHT / 2, wf, HEIGHT, FRAME_W, FRAME_H)
        frag += body + '</svg>' + END
        out.append((m.end(), frag))
    for pos, frag in reversed(out):
        svg = svg[:pos] + frag + svg[pos:]
    return svg, len(out)


if __name__ == '__main__':
    pages = Path(sys.argv[1] if len(sys.argv) > 1 else HERE.parent.parent / 'MushafPages')
    body = build()
    n = 0
    for f in sorted(pages.glob('*.svg')):
        s = f.read_text(encoding='utf-8')
        new, k = inject(s, body)
        if new != s:
            f.write_text(new, encoding='utf-8'); n += k
    print('frames:', n)
