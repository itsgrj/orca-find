#!/usr/bin/env python3
"""Puts each Paper design screen next to the matching app screenshot, so drift is easy to spot by eye.

Usage: compose.py <pairs.json> <paper dir> <out dir> <app dir> [<app dir> ...]
  <paper dir> has one folder per Paper page, holding that page's exported screens (<screen name>.png).
  App screenshots are looked up in each <app dir> in turn.
Writes <out dir>/pairs/*.png (design left, app right) and <out dir>/index.html, and prints what's missing:
design screens with no app screenshot, app screenshots that weren't found, and Paper screens nobody paired yet.
The two sides use different sample content, so this is for spotting layout and style drift, not a pixel match.
"""
import html, json, os, re, sys
from PIL import Image, ImageDraw, ImageFont

pairs_path, paper_dir, out_dir, *app_dirs = sys.argv[1:]
pairs = {k: v for k, v in json.load(open(pairs_path)).items() if not k.startswith("_")}
os.makedirs(os.path.join(out_dir, "pairs"), exist_ok=True)
for f in os.listdir(os.path.join(out_dir, "pairs")):
    os.remove(os.path.join(out_dir, "pairs", f))

try:
    font = ImageFont.truetype("/System/Library/Fonts/Supplemental/Arial.ttf", 22)
except OSError:
    font = ImageFont.load_default()

SIDE_W, HEAD, GAP = 1000, 44, 24


def find_app(name):
    for d in app_dirs:
        p = os.path.join(d, name + ".png")
        if os.path.exists(p):
            return p
    return None


def fit(img):
    img = img.convert("RGB")
    return img.resize((SIDE_W, round(img.height * SIDE_W / img.width)), Image.LANCZOS)


def slug(s):
    return re.sub(r"[^a-z0-9]+", "-", s.lower()).strip("-")


rows, missing_app, missing_paper, unpaired = [], [], [], []
for page, screens in pairs.items():
    page_dir = os.path.join(paper_dir, page)
    exported = {f[:-4] for f in os.listdir(page_dir) if f.endswith(".png")} if os.path.isdir(page_dir) else set()
    unpaired += [f"{page} › {s}" for s in sorted(exported - set(screens))]
    for screen, app_name in screens.items():
        paper_png = os.path.join(page_dir, screen + ".png")
        if not os.path.exists(paper_png):
            missing_paper.append(f"{page} › {screen}")
            continue
        if app_name is None:
            missing_app.append(f"{page} › {screen} (no app screenshot for this yet)")
            continue
        app_png = find_app(app_name)
        if app_png is None:
            missing_app.append(f"{page} › {screen} (expected {app_name}.png)")
            continue
        left, right = fit(Image.open(paper_png)), fit(Image.open(app_png))
        h = max(left.height, right.height)
        sheet = Image.new("RGB", (SIDE_W * 2 + GAP, h + HEAD), (40, 40, 40))
        sheet.paste(left, (0, HEAD))
        sheet.paste(right, (SIDE_W + GAP, HEAD))
        d = ImageDraw.Draw(sheet)
        d.text((10, 10), f"DESIGN · {page} › {screen}", fill=(255, 220, 0), font=font)
        d.text((SIDE_W + GAP + 10, 10), f"APP · {app_name}", fill=(120, 220, 255), font=font)
        name = f"{slug(page)}--{slug(screen)}.png"
        sheet.save(os.path.join(out_dir, "pairs", name))
        rows.append((page, screen, app_name, name))

with open(os.path.join(out_dir, "index.html"), "w") as f:
    f.write("<!doctype html><meta charset=utf-8><title>Paper vs app</title>"
            "<style>body{font:14px -apple-system,sans-serif;background:#1c1c1c;color:#ddd;margin:24px}"
            "img{width:100%;border:1px solid #444;margin:6px 0 28px}h2{margin-top:36px}li{margin:3px 0}</style>")
    f.write(f"<h1>Paper design vs the app</h1><p>{len(rows)} pairs. Design on the left, app on the right. "
            "Sample content differs; look for layout, spacing, colour and wording drift.</p>")
    for title, items in (("App screenshot missing", missing_app), ("Not exported from Paper", missing_paper),
                         ("Paper screens with no pairing yet (add them to pairs.json)", unpaired)):
        if items:
            f.write(f"<h2>{title}</h2><ul>" + "".join(f"<li>{html.escape(i)}</li>" for i in items) + "</ul>")
    page = None
    for p, screen, app_name, name in rows:
        if p != page:
            f.write(f"<h2>{html.escape(p)}</h2>"); page = p
        f.write(f"<div>{html.escape(screen)} ↔ {html.escape(app_name)}</div><img src='pairs/{name}'>")

print(f"{len(rows)} pairs in {out_dir}/pairs")
for title, items in (("App screenshot missing", missing_app), ("Not exported from Paper", missing_paper), ("Not paired yet", unpaired)):
    for i in items:
        print(f"{title}: {i}")
