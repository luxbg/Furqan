#!/usr/bin/env python3
"""Page frame and hizb marker as sharp vector art, in the style of the printed
Madinah Mushaf: a scalloped band with a lotus crown, S-scroll vines, almond
buds, leaf lobes and an inner rule, with a rosette in each corner.

Drawn from plain curves (no tracing), so it stays crisp at any size. Every
tone is a named slot in a palette, so restyling is a one-line change.

    python3 -I build.py [out.svg]     # writes the art the app inlines
"""
import math, sys
from pathlib import Path

HERE = Path(__file__).parent

# page units (viewBox 382.68 x 547.09); the frame is 293.2 x 450.5 on a regular page
W, H = 293.2, 450.5
D = 15.6                     # band depth = corner cell size
NH, NV = 6, 9                # tiles along the top/bottom and the sides: pitch (W-2D)/NH ~ (H-2D)/NV
P = (W - 2 * D) / NH

# the tile is drawn in this box, then scaled to P x D
P0, D0, A = 47.5, 17.6, 23.75
RULE = 3.5                   # inner rule thickness, tile units

# app palette: the surah band's tones (bg #242322, stone #7d786f, gold #c9a24a); gold on the outer border and flower hearts, like the band
APP = {
    'field':  '#2c2b2a',   # hizb marker's text panel
    'body':   '#2c2b2a',
    'edge':   '#3b3a38',
    'ground': '#171615',
    'leaf':   '#1f1e1d',
    'light':  '#7d786f',
    'petal':  '#3b3a38',
    'petal2': '#c9a24a',
}

# colours of the printed page, for reference
PRINT = {
    'field':  '#d9e8dc',
    'body':   '#8fbfa0',
    'edge':   '#5f9a78',
    'ground': '#1f5a37',
    'leaf':   '#2e9a5b',
    'light':  '#e6efe6',
    'petal':  '#e0609a',
    'petal2': '#f2c94c',
}


def f(v):
    return ('%.3f' % v).rstrip('0').rstrip('.')


def pts(*p):
    return ' '.join('%s %s' % (f(x), f(y)) for x, y in p)


def stroke(c, w, slot='light'):
    return 'fill="none" stroke="%s" stroke-width="%s" stroke-linecap="round" stroke-linejoin="round"' % (c[slot], w)


def shape(d, fill, c, w='.3'):
    return '<path d="%s" fill="%s" stroke="%s" stroke-width="%s" stroke-linejoin="round"/>' % (d, fill, c['light'], w)


def leaf(bx, by, ang, ln, w, c):
    """Teardrop from base (bx,by) pointing at ang degrees."""
    a = math.radians(ang)
    ux, uy, vx, vy = math.cos(a), math.sin(a), -math.sin(a), math.cos(a)
    tip = (bx + ux * ln, by + uy * ln)
    q1 = (bx + ux * ln * .3 + vx * w, by + uy * ln * .3 + vy * w)
    q2 = (bx + ux * ln * .3 - vx * w, by + uy * ln * .3 - vy * w)
    return shape('M%sQ%s %sQ%s %sZ' % (pts((bx, by)), pts(q1), pts(tip), pts(q2), pts((bx, by))), c['leaf'], c)


def rosette(cx, cy, r, n, c):
    """n petals around a gold heart; r is the overall radius."""
    out = []
    for k in range(n):
        a = 360.0 * k / n - 90
        px, py = cx + math.cos(math.radians(a)) * r * .5, cy + math.sin(math.radians(a)) * r * .5
        out.append('<ellipse cx="%s" cy="%s" rx="%s" ry="%s" transform="rotate(%s %s %s)" fill="%s" stroke="%s" stroke-width=".3"/>'
                   % (f(px), f(py), f(r * .26), f(r * .5), f(a + 90), f(px), f(py), c['petal'], c['light']))
    out.append('<circle cx="%s" cy="%s" r="%s" fill="%s"/>' % (f(cx), f(cy), f(r * .2), c['petal2']))
    return ''.join(out)


def top_profile(dy=0.0):
    """Outer edge from the left cusp to the right cusp: lotus crown at the axis, scalloped valleys, bud cusps at the ends."""
    segs = [((A + 1.6, 1.0), (A + 3.0, 1.8), (A + 4.4, 2.3)),       # right half, from the crown tip outwards
            ((A + 9.0, 3.0), (A + 12.5, 4.0), (A + 15.0, 3.9)),
            ((A + 18.5, 3.8), (A + 21.0, 2.4), (P0, 1.3))]
    starts = [(A, 0.0)] + [s[2] for s in segs[:-1]]
    d = 'M%s' % pts((0, 1.3 + dy))
    for (c1, c2, e), s in reversed(list(zip(segs, starts))):         # left half: the same curves, mirrored, walked backwards
        d += 'C%s %s %s' % tuple(pts((P0 - x, y + dy)) for x, y in (c2, c1, s))
    for c1, c2, e in segs:
        d += 'C%s %s %s' % tuple(pts((x, y + dy)) for x, y in (c1, c2, e))
    return d


def tile(c):
    """One repeat of the band, outer edge on top, lotus on the axis, almond buds on the boundaries."""
    ov = .3     # neighbouring tiles overlap a hair so joins never show the page through
    bottom = lambda y: 'L%s L%s Z' % (pts((P0 + ov, y)), pts((-ov, y)))
    body = ('<path d="%s%s" fill="%s"/><path d="%s" %s/>' % (top_profile(), bottom(D0), c['body'], top_profile(), stroke(c, .4, 'petal2')))
    ground = '<path d="%s%s" fill="%s"/>' % (top_profile(1.8), bottom(D0 - RULE), c['ground'])
    half = ''.join([
        # S-scroll vine and a lower scroll, both curling at the end
        '<path d="M%sC%s %s %sC%s %s %sC%s %s %s" %s/>' % (
            pts((A + 3.6, 13.4)), pts((A + 8, 16.4)), pts((A + 13, 15)), pts((A + 15.2, 10.8)),
            pts((A + 17.2, 7)), pts((A + 20.8, 6.4)), pts((A + 22.4, 8.6)),
            pts((A + 23.6, 10.4)), pts((A + 22, 12)), pts((A + 20.6, 11)), stroke(c, .7)),
        '<path d="M%sC%s %s %sC%s %s %s" %s/>' % (
            pts((A + 3.4, 11.2)), pts((A + 6, 8.4)), pts((A + 10, 7)), pts((A + 13, 8.2)),
            pts((A + 15.2, 9.1)), pts((A + 15, 11.8)), pts((A + 13, 11.5)), stroke(c, .5)),
        leaf(A + 7.8, 9.8, -28, 8.6, 2.9, c),
        # almond bud on the tile boundary: the neighbour draws the other half
        '<ellipse cx="%s" cy="9.4" rx="1.7" ry="3.5" fill="%s" stroke="%s" stroke-width=".3"/>' % (f(P0), c['petal'], c['light']),
        '<path d="M%sC%s %s %s" %s/>' % (pts((P0 - 3.4, 12.6)), pts((P0 - 1.8, 11.4)), pts((P0 - 1.2, 12.8)), pts((P0, 13.8)), stroke(c, .4)),
    ])
    side = shape('M%sC%s %s %sC%s %s %sZ' % (
        pts((A + .8, 10.4)), pts((A + 1.6, 7.6)), pts((A + 4.8, 6.2)), pts((A + 6.6, 6.8)),
        pts((A + 6.2, 9)), pts((A + 3.8, 11)), pts((A + .8, 11.2))), c['petal'], c)
    lotus = '<g transform="translate(%s 9) scale(1.18) translate(%s -9)">' % (f(A), f(-A)) + side + \
        '<use href="#pf-side" transform="translate(%s 0) scale(-1 1)"/>' % f(2 * A) + ''.join([
        shape('M%sC%s %s %sC%s %s %sZ' % (
            pts((A, 3.6)), pts((A + 2.3, 5.4)), pts((A + 2.8, 8.4)), pts((A, 10.8)),
            pts((A - 2.8, 8.4)), pts((A - 2.3, 5.4)), pts((A, 3.6))), c['petal'], c),
        '<ellipse cx="%s" cy="12.4" rx="2.3" ry="1.5" fill="%s" stroke="%s" stroke-width=".3"/>' % (f(A), c['petal'], c['light']),
        '<circle cx="%s" cy="10.4" r=".85" fill="%s"/>' % (f(A), c['petal2']),
    ]) + '</g>'
    rule = ('<rect x="%s" y="%s" width="%s" height="%s" fill="%s"/><path d="M%s %sH%s M%s %sH%s" %s/>') % (
        f(-ov), f(D0 - RULE), f(P0 + 2 * ov), f(RULE), c['edge'],
        f(-ov), f(D0 - RULE), f(P0 + ov), f(-ov), f(D0 - 1.7), f(P0 + ov), stroke(c, .3))
    return ('<g id="pf-t" transform="scale(%s %s)">%s%s<g id="pf-hf">%s</g>'
            '<use href="#pf-hf" transform="translate(%s 0) scale(-1 1)"/><g id="pf-side">%s</g>%s%s</g>') % (
        f(P / P0), f(D / D0), body, ground, half, f(P0), side, lotus, rule)


def corner(c):
    """Corner cell: D x D with the outer corner at the origin; the arms' tiles start at its far edges."""
    r = RULE * D / D0
    # outline only along the two outer edges: the arms' tiles continue the other two
    # the arms' tiles are drawn at scale D/D0, so their outline and ground start at 1.3 and 3.1 times that; match it or the joins step
    k = D / D0
    z = D / 15.6   # corner ornament scale: 1 at the full band depth
    o, g = 1.3 * k, 3.1 * k
    q, q2 = 5.3 * z, 5.1 * z
    body = ('<path d="M%s %sV%sQ%s %s %s %sH%sV%sZ" fill="%s"/><path d="M%s %sH%sQ%s %s %s %sV%s" %s/>'
            % (f(o), f(D), f(q), f(o), f(o), f(q), f(o), f(D), f(D), c['body'], f(D), f(o), f(q), f(o), f(o), f(o), f(q), f(D), stroke(c, .4, 'petal2')))
    ground = ('<path d="M%s %sQ%s %s %s %sH%sV%sH%sV%sH%sZ" fill="%s"/>'
              % (f(g), f(q2), f(g), f(g), f(q2), f(g), f(D), f(D - r), f(D - r), f(D), f(g), c['ground']))
    rule = ('<rect x="%s" y="%s" width="%s" height="%s" fill="%s"/><path d="M%s %sH%sV%s M%s %sH%sV%s" %s/>'
            % (f(D - r), f(D - r), f(r), f(r), c['edge'], f(D), f(D - r), f(D - r), f(D), f(D), f(D - r / 2), f(D - r / 2), f(D), stroke(c, .3)))
    mid = (3.1 + D - r) / 2
    deco = leaf(mid + 3.6 * z, mid, 0, 3.4 * z, 1.2 * z, c) + leaf(mid, mid + 3.6 * z, 90, 3.4 * z, 1.2 * z, c) + rosette(mid, mid, 6.4 * z, 8, c)
    return '<g id="pf-c">%s%s%s%s</g>' % (body, ground, deco, rule)


def frame(c=APP, thin=1.0):
    """Frame at the origin, W x H: tiles along the four sides and a cell in each corner.

    thin < 1 draws a thinner band: depth D*thin with proportionally more tiles. The inner rule stays where it is (the text area and
    the data-size do not change); the outer edge moves in by the difference, so the frame sits inset in its W x H box."""
    if thin != 1.0:
        global W, H, D, P, NH, NV
        saved = W, H, D, P, NH, NV
        inset = D * (1 - thin)
        try:
            W, H, D = W - 2 * inset, H - 2 * inset, D * thin
            NH, NV = round(NH / thin), round(NV / thin)
            P = (W - 2 * D) / NH
            inner = frame(c)
        finally:
            W, H, D, P, NH, NV = saved
        return inner.replace('<g id="pf-frame" data-size="%s %s">' % (f(W - 2 * inset), f(H - 2 * inset)),
                             '<g id="pf-frame" data-size="%s %s"><g transform="translate(%s %s)">' % (f(W), f(H), f(inset), f(inset)), 1)[:-4] + '</g></g>'
    items = []
    for i in range(NH):
        x = D + i * P
        items += ['<use href="#pf-t" transform="translate(%s 0)"/>' % f(x),
                  '<use href="#pf-t" transform="matrix(1 0 0 -1 %s %s)"/>' % (f(x), f(H))]
    ps = (H - 2 * D) / NV
    for i in range(NV):
        y = D + i * ps
        # the tile mirrors about its axis, so a transpose reads like a rotation (x runs down the side, y inwards)
        s = ps / P
        items += ['<use href="#pf-t" transform="matrix(0 %s 1 0 0 %s)"/>' % (f(s), f(y)),
                  '<use href="#pf-t" transform="matrix(0 %s -1 0 %s %s)"/>' % (f(s), f(W), f(y))]
    for m in ('1 0 0 1 0 0', '-1 0 0 1 %s 0' % f(W), '1 0 0 -1 0 %s' % f(H), '-1 0 0 -1 %s %s' % (f(W), f(H))):
        items.append('<use href="#pf-c" transform="matrix(%s)"/>' % m)
    return '<g id="pf-frame" data-size="%s %s"><defs>%s%s</defs>%s</g>' % (f(W), f(H), tile(c), corner(c), ''.join(items))


def hairline_frame(c=APP):
    """Thinnest trial: the inner rule, one gold hairline 2.2 units outside it, and a small rosette on each corner."""
    r = RULE * D / D0
    gap = 2.2
    o = D - r - gap                      # the gold line's offset from the box edge
    rule = ('<path d="M%s %sH%sV%sH%sZ" fill="none" stroke="%s" stroke-width="%s"/>'
            % (f(D - r / 2), f(D - r / 2), f(W - D + r / 2), f(H - D + r / 2), f(D - r / 2), c['edge'], f(r)))
    lines = ('<path d="M%s %sH%sV%sH%sZ" %s/>' % (f(D - r), f(D - r), f(W - D + r), f(H - D + r), f(D - r), stroke(c, .3))
             + '<path d="M%s %sH%sV%sH%sZ" %s/>' % (f(D), f(D), f(W - D), f(H - D), f(D), stroke(c, .3)))
    gold = '<rect x="%s" y="%s" width="%s" height="%s" rx="1.2" %s/>' % (f(o), f(o), f(W - 2 * o), f(H - 2 * o), stroke(c, .4, 'petal2'))
    dots = ''.join(rosette(x, y, 6.0, 8, c) for x, y in ((o, o), (W - o, o), (o, H - o), (W - o, H - o)))
    return '<g id="pf-frame" data-size="%s %s">%s%s%s%s</g>' % (f(W), f(H), rule, lines, gold, dots)


def hizb_art(c=APP):
    """Hizb marker with the middle of its text panel on the origin; data-box is its box around that point."""
    def arch(i, top):
        l, r, b = -18 + i, 18 - i, 18 - i
        return ('M%s %sV-10C%s -22 -11 -26 -7 -32C-5 -35 -2.5 -37 0 %sC2.5 -37 5 -35 7 -32C11 -26 %s -22 %s -10V%sZ'
                % (f(l), f(b), f(l), f(top), f(r), f(r), f(b)))
    panel = 'M-13.4 13.8V-8C-13.4 -12 -10 -14.2 -6.5 -14.2H6.5C10 -14.2 13.4 -12 13.4 -8V13.8Z'
    inner = 'M-12 12.6V-7.8C-12 -10.8 -9.4 -12.8 -6.2 -12.8H6.2C9.4 -12.8 12 -10.8 12 -7.8V12.6Z'
    body = ''.join([
        shape(arch(0, -41), c['body'], c, '.5'),
        '<path d="%s" fill="%s"/>' % (arch(2.3, -37.2), c['ground']),
        shape(panel, c['field'], c, '.4'),
        '<path d="%s" %s/>' % (inner, stroke(c, .25)),
        # crown: a lotus bud between two leaf sweeps and two curls
        '<path d="M-2.2 -15.4C-8 -15.8 -11.6 -18.6 -10.6 -21.8C-9.8 -24.2 -6.6 -23.8 -6.8 -21.6'
        'M2.2 -15.4C8 -15.8 11.6 -18.6 10.6 -21.8C9.8 -24.2 6.6 -23.8 6.8 -21.6" %s/>' % stroke(c, .55),
        leaf(-1.3, -19.5, -128, 9.5, 2.9, c), leaf(1.3, -19.5, -52, 9.5, 2.9, c),
        shape('M0 -31C2.4 -28 2.8 -23.6 0 -19.6C-2.8 -23.6 -2.4 -28 0 -31Z', c['petal'], c, '.35'),
        '<circle cx="0" cy="-23.6" r=".95" fill="%s"/>' % c['petal2'],
    ])
    return '<g id="pf-hizb-art" data-box="-18.5 -41.5 37 60">%s</g>' % body


def juz_art(c=APP):
    """Marker for a juz or full hizb: a tall pointed cartouche, a lotus bud with interlaced rings at each end,
    hairlines past the tips. The two-row text sits in the panel, centred on the origin."""
    outer = ('M0 -40C2.4 -36.5 6.8 -33.5 9.6 -29.4C13.2 -24.2 16.6 -21 16.6 -14V14C16.6 21 13.2 24.2 9.6 29.4C6.8 33.5 2.4 36.5 0 40'
             'C-2.4 36.5 -6.8 33.5 -9.6 29.4C-13.2 24.2 -16.6 21 -16.6 14V-14C-16.6 -21 -13.2 -24.2 -9.6 -29.4C-6.8 -33.5 -2.4 -36.5 0 -40Z')
    panel = 'M-11.6 -14C-11.6 -17 -9 -19.5 -6 -19.5H6C9 -19.5 11.6 -17 11.6 -14V14C11.6 17 9 19.5 6 19.5H-6C-9 19.5 -11.6 17 -11.6 14Z'
    inner = 'M-10.4 -13.4C-10.4 -16 -8.4 -18.2 -5.8 -18.2H5.8C8.4 -18.2 10.4 -16 10.4 -13.4V13.4C10.4 16 8.4 18.2 5.8 18.2H-5.8C-8.4 18.2 -10.4 16 -10.4 13.4Z'
    crown = ''.join([
        '<circle cx="-2.3" cy="-24.6" r="3.4" %s/><circle cx="2.3" cy="-24.6" r="3.4" %s/>' % (stroke(c, .45), stroke(c, .45)),
        leaf(-1.2, -23.8, -150, 8.2, 2.7, c), leaf(1.2, -23.8, -30, 8.2, 2.7, c),
        '<path d="M-5 -19.8C-10 -20 -13.5 -23 -12.4 -26.2M5 -19.8C10 -20 13.5 -23 12.4 -26.2" %s/>' % stroke(c, .5),
        shape('M0 -33.5C2.6 -30.5 2.9 -26 0 -22C-2.9 -26 -2.6 -30.5 0 -33.5Z', c['petal'], c, '.35'),
        '<circle cx="0" cy="-27.4" r=".9" fill="%s"/>' % c['petal2'],
    ])
    body = ''.join([
        shape(outer, c['body'], c, '.5'),
        '<path d="%s" fill="%s" transform="scale(.86 .9)"/>' % (outer, c['ground']),
        shape(panel, c['field'], c, '.4'),
        '<path d="%s" %s/>' % (inner, stroke(c, .25)),
        crown, '<g transform="scale(1 -1)">%s</g>' % crown,
        '<circle cx="0" cy="-41.3" r=".9" fill="%s"/><circle cx="0" cy="41.3" r=".9" fill="%s"/>' % (c['light'], c['light']),
        '<path d="M0 -42.2V-54M0 42.2V54" %s/>' % stroke(c, .5),
    ])
    return '<g id="pf-juz-art" data-box="-17.5 -54.5 35 109">%s</g>' % body


def art(c=APP, frame_art=None):
    """Shared art for the app: the frame and the two hizb markers as one hidden <svg>."""
    # zero-size and explicitly visible: the app hides its art container, and clip paths inherit that
    return '<svg xmlns="http://www.w3.org/2000/svg" width="0" height="0" visibility="visible">%s%s%s</svg>' % (frame_art or frame(c), hizb_art(c), juz_art(c))

# DEBUG trials (QURAN_FRAME=a|b|c): band 25% / 45% thinner, then a gold hairline with minimal ornament
VARIANTS = {'a': lambda: frame(thin=.75), 'b': lambda: frame(thin=.55), 'c': hairline_frame}


if __name__ == '__main__':
    out = Path(sys.argv[1] if len(sys.argv) > 1 else HERE.parent.parent / 'Quran/Resources/PageFrameArt.svg')
    out.write_text(art(), encoding='utf-8')
    print(out, len(art()) // 1024, 'KB')
    for k, make in VARIANTS.items():
        v = out.with_name('%s-%s%s' % (out.stem, k, out.suffix))
        v.write_text(art(frame_art=make()), encoding='utf-8')
        print(v, len(v.read_text()) // 1024, 'KB')
