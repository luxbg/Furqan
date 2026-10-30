#!/usr/bin/env python3
"""One-off: trace the chapter-header band (rendered from the Ayah.app asset
catalog, `newTintedChapterHeader`, 2280x256) into per-tone vector layers.

    swift-render the image to PNG, then:
    python3 -I trace_band.py header.png

Writes band_layers.json: {"w", "h", "layers": [{"slot", "d"}]} in painter's
order. build_frame.py recolors the slots, so the band stays themeable.
"""
import json, subprocess, sys, re, tempfile
from pathlib import Path
from PIL import Image
import numpy as np
from scipy import ndimage

# slot name -> source gray (r) that represents it
TONES = {'dark': 25, 'dark2': 34, 'field': 45, 'mid': 60, 'light': 113}


def trace(mask):
    with tempfile.TemporaryDirectory() as d:
        pbm = Path(d) / 'm.pbm'
        Image.fromarray(np.where(mask, 0, 255).astype(np.uint8)).convert('1').save(pbm)   # potrace: black = ink
        out = subprocess.run(['potrace', '-s', '-t', '3', '-a', '1.1', '-O', '0.5',
                              '-u', '10', '-o', '-', str(pbm)], capture_output=True, text=True, check=True).stdout
    return ' '.join(re.findall(r'<path[^>]*\sd="([^"]+)"', out, flags=re.S)).replace('\n', ' ')


def main(src):
    im = Image.open(src).convert('RGBA')
    a = np.array(im)
    h, w = a.shape[:2]
    alpha = a[..., 3] > 127
    r = a[..., 0].astype(int)
    names = list(TONES)
    grays = np.array([TONES[n] for n in names])
    cls = np.abs(r[..., None] - grays).argmin(-1)
    layers = [{'slot': 'field', 'd': trace(alpha), 'sil': True}]     # silhouette underlay
    for i, n in enumerate(names):
        if n == 'field':
            continue
        layers.append({'slot': n, 'd': trace(alpha & (cls == i))})
    # potrace -u 10 => coords x10, y flipped within the bitmap height
    # accent = light linework on the outer border, around the cartouche
    # pocket, and on the two flower hearts; drawn over the full light layer
    light = alpha & (cls == names.index('light'))
    lab, n = ndimage.label(~alpha)
    edge = set(np.unique(np.concatenate([lab[0], lab[-1], lab[:, 0], lab[:, -1]])))
    pocket = np.isin(lab, [i for i in range(1, n + 1) if i not in edge])
    exterior = ~alpha & ~pocket
    near = (ndimage.distance_transform_edt(~exterior) <= 16) | (ndimage.distance_transform_edt(~pocket) <= 14)
    yy, xx = np.mgrid[:h, :w]
    for cx in (337, 1942):
        near |= (xx - cx) ** 2 + (yy - 127) ** 2 <= 30 ** 2
    layers.append({'slot': 'accent', 'd': trace(light & near)})
    json.dump({'w': w, 'h': h, 'scale': 10, 'layers': layers}, open(Path(__file__).parent / 'band_layers.json', 'w'))
    print(w, h, [(l['slot'], len(l['d'])) for l in layers])


main(sys.argv[1])
