#!/usr/bin/env python3
"""Builds the home-screen widgets' data: fun facts and 100 wines to try (with small bottle pictures), straight from the app's
library, so the widget extension needs no shared storage. Run after content changes: python3 tools/build_widget_data.py"""
import json, os
import numpy as np
from PIL import Image, ImageFilter
from scipy import ndimage
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
APP = os.path.join(ROOT, "Jeroboam")
lib = json.load(open(os.path.join(APP, "Resources/Content/library.json")))
OUT = os.path.join(APP, "JeroWidget/Resources")
BOT = os.path.join(OUT, "Bottles")
os.makedirs(BOT, exist_ok=True)
for f in os.listdir(BOT): os.remove(os.path.join(BOT, f))

# the full-size originals (tools/compress_photos.py keeps them in media/photos-original)
ORIG = os.path.join(APP, "..", "media", "photos-original")
great = [g for g in lib["great"] if g.get("bottle") and os.path.exists(os.path.join(ORIG, g["bottle"] + ".jpg"))]
great.sort(key=lambda g: (-(g.get("criticScore") or 0), g["name"]))
top = great[:100]
def bottle_shape(fg):
    """A white label reaching the bottle's side joins the white background, so the flood fill eats it (Clos de Tart's label
    came out see-through). A bottle is a cylinder below its shoulders: every row between the first and last full-width rows
    is filled from the body's left edge to its right edge; holes inside are filled too."""
    fg = ndimage.binary_fill_holes(fg)
    rows = [np.flatnonzero(r) for r in fg]
    spans = [(r[0], r[-1]) if len(r) else None for r in rows]
    widths = np.array([(s[1] - s[0] + 1) if s else 0 for s in spans])
    if widths.max() < 10: return fg
    full = np.flatnonzero(widths >= 0.93 * np.percentile(widths[widths > 0], 90))
    if len(full) < 5: return fg
    left = int(np.median([spans[i][0] for i in full])); right = int(np.median([spans[i][1] for i in full]))
    out = fg.copy()
    for y in range(full[0], full[-1] + 1):
        out[y, left:right + 1] = True
    return out

wines = []
for g in top:
    src = Image.open(os.path.join(ORIG, g["bottle"] + ".jpg")).convert("RGB")
    h = 420
    im = src.resize((round(src.width * h / src.height), h), Image.LANCZOS)
    # cut the bottle out of its white studio background: light pixels connected to the picture's edge become transparent
    a = np.asarray(im).astype(np.int16)
    light = (a.min(axis=2) >= 232) | ((a.max(axis=2) - a.min(axis=2) <= 10) & (a.min(axis=2) >= 214))
    lab, n = ndimage.label(light)
    edge = set(np.unique(np.concatenate([lab[0], lab[-1], lab[:, 0], lab[:, -1]]))) - {0}
    bg = np.isin(lab, list(edge))
    bg = ndimage.binary_opening(bg, iterations=1) | bg & ~ndimage.binary_dilation(~bg, iterations=2)
    bg = ~bottle_shape(~bg)
    alpha = Image.fromarray(((~bg) * 255).astype(np.uint8)).filter(ImageFilter.GaussianBlur(0.9))
    out = im.convert("RGBA"); out.putalpha(alpha)
    out.save(os.path.join(BOT, g["id"] + ".png"), optimize=True)
    why = g.get("why") or g.get("what") or ""
    wines.append({"id": g["id"], "name": g["name"], "zone": g.get("zone") or g.get("area") or "", "color": g.get("color", "red"),
                  "price": g.get("avgPrice"), "score": g.get("criticScore"), "why": why})
data = {"facts": lib["facts"], "wines": wines}
json.dump(data, open(os.path.join(OUT, "widget.json"), "w"), ensure_ascii=False, separators=(",", ":"))
print(len(data["facts"]), "facts,", len(wines), "wines")
