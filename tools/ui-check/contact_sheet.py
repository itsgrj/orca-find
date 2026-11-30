#!/usr/bin/env python3
"""Puts many screenshots on a few labelled pages, so they can be looked over quickly (tools/ui-check.sh).
Usage: contact_sheet.py <screenshots dir> <out dir> [per page, default 6] [prefix filter]
"""
import os, sys
from PIL import Image, ImageDraw, ImageFont

src, out = sys.argv[1], sys.argv[2]
per = int(sys.argv[3]) if len(sys.argv) > 3 else 6
prefix = sys.argv[4] if len(sys.argv) > 4 else ""
import shutil; shutil.rmtree(out, ignore_errors=True); os.makedirs(out, exist_ok=True)
files = sorted(f for f in os.listdir(src) if f.endswith(".png") and f.startswith(prefix))
W, COLS = 1000, 2
try: font = ImageFont.truetype("/System/Library/Fonts/Helvetica.ttc", 22)
except Exception: font = ImageFont.load_default()
for p in range(0, len(files), per):
    chunk = files[p:p + per]
    tiles = []
    for f in chunk:
        im = Image.open(os.path.join(src, f)).convert("RGB")
        im = im.resize((W, max(1, int(im.height * W / im.width))))
        tiles.append((f, im))
    rows = [tiles[i:i + COLS] for i in range(0, len(tiles), COLS)]
    height = sum(max(t[1].height for t in r) + 40 for r in rows)
    sheet = Image.new("RGB", (COLS * W + (COLS + 1) * 10, height + 10), (60, 60, 60))
    d = ImageDraw.Draw(sheet); y = 10
    for r in rows:
        x = 10
        for f, im in r:
            d.text((x, y + 6), f, fill=(255, 255, 0), font=font)
            sheet.paste(im, (x, y + 34)); x += W + 10
        y += max(t[1].height for t in r) + 40
    sheet.save(os.path.join(out, f"sheet-{p // per + 1:02d}.png"))
print(f"{(len(files) + per - 1) // per} pages in {out}")
