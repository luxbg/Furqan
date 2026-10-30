#!/usr/bin/env python3
"""Surah-name band as an SVG fragment, recolored to the app palette.

Geometry comes from band_layers.json (traced by trace_band.py): five tone
layers (silhouette/field, dark, dark2, mid, light) in painter's order. Each
tone is a named slot in PALETTE, so restyling the band is a one-line change.
"""
import json
from pathlib import Path

HERE = Path(__file__).parent
_DATA = json.loads((HERE / 'band_layers.json').read_text())
FRAME_W, FRAME_H = _DATA['w'], _DATA['h']

# app palette: bg #242322, accent #FFC94A, stone #C7C2B8
PALETTE = {
    'field':  '#2c2b2a',   # band body, just above the page bg
    'dark':   '#171615',   # deep recesses
    'dark2':  '#1f1e1d',
    'mid':    '#3b3a38',   # petal / vine fills
    'light':  '#7d786f',   # linework, warm stone
    'accent': '#c9a24a',   # gold: outer border, cartouche edge, flower hearts only
}

# ayah-end markers share the band's scheme: stone ring, white number
MARKER_RING = '#9b958a'
MARKER_NUMBER = '#ffffff'


def build(palette=PALETTE):
    s = _DATA['scale']
    paths = ''.join('<path fill="%s" d="%s"/>' % (palette[l['slot']], l['d']) for l in _DATA['layers'])
    return '<g transform="translate(0 %d) scale(%s -%s)">%s</g>' % (FRAME_H, 1 / s, 1 / s, paths)


if __name__ == '__main__':
    print(len(build()))
