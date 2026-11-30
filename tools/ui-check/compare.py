#!/usr/bin/env python3
"""Compares the latest screenshots with the approved ones (tools/ui-check.sh).

Prints one line per screen that is new, changed or missing, and writes report.html with
approved / latest / changes side by side (changed areas outlined in magenta).
Usage: compare.py <approved dir> <latest dir> <report dir>
"""
import os, sys, html
from PIL import Image, ImageChops, ImageDraw

approved, latest, out = sys.argv[1:4]
os.makedirs(os.path.join(out, "diff"), exist_ok=True)
LEVEL = 40        # a pixel counts as changed when a channel moves more than this (ignores anti-aliasing)
MIN_SHARE = 0.0005  # and a screen counts as changed when more than 0.05% of its pixels did

names = sorted(set(f for d in (approved, latest) if os.path.isdir(d) for f in os.listdir(d) if f.endswith(".png")))
rows, changed, new, missing = [], [], [], []
for n in names:
    a, b = os.path.join(approved, n), os.path.join(latest, n)
    if not os.path.exists(b):
        missing.append(n); rows.append((n, "missing", a, None, None, "")); continue
    if not os.path.exists(a):
        new.append(n); rows.append((n, "new", None, b, None, "")); continue
    ia, ib = Image.open(a).convert("RGB"), Image.open(b).convert("RGB")
    if ia.size != ib.size:
        changed.append((n, 100.0, "size changed")); rows.append((n, "changed", a, b, None, f"size {ia.size} → {ib.size}")); continue
    d = ImageChops.difference(ia, ib).convert("L").point(lambda v: 255 if v > LEVEL else 0)
    count = sum(1 for v in d.getdata() if v)
    share = count / (d.width * d.height)
    if share <= MIN_SHARE:
        rows.append((n, "same", a, b, None, "")); continue
    box = d.getbbox()
    marked = ib.copy()
    ImageDraw.Draw(marked).rectangle(box, outline=(255, 0, 255), width=6)
    mask = d.convert("1")
    marked.paste((255, 0, 255), mask=mask)
    dp = os.path.join(out, "diff", n)
    marked.save(dp)
    scale = 2 if ib.width > 1500 else 1  # renders are 2×; report boxes in window points
    where = f"area x {box[0]//scale}–{box[2]//scale}, y {box[1]//scale}–{box[3]//scale}"
    changed.append((n, share * 100, where)); rows.append((n, "changed", a, b, dp, f"{share*100:.2f}% of pixels · {where}"))

def rel(p): return html.escape(os.path.relpath(p, out)) if p else ""
cells = []
for n, status, a, b, dp, note in rows:
    if status == "same": continue
    imgs = "".join(f'<figure><figcaption>{t}</figcaption><a href="{rel(p)}"><img src="{rel(p)}"></a></figure>' for t, p in (("Approved", a), ("Latest", b), ("Changes", dp)) if p)
    cells.append(f'<section class="{status}"><h2>{html.escape(n)} <span>{status}</span></h2><p>{html.escape(note)}</p><div>{imgs}</div></section>')
same = sum(1 for r in rows if r[1] == "same")
page = f"""<!doctype html><meta charset="utf-8"><title>UI check</title>
<style>body{{font:14px -apple-system,sans-serif;margin:24px;background:#f4f4f5;color:#111}}
section{{background:#fff;border-radius:12px;padding:16px;margin:0 0 16px}}h2{{font-size:15px;margin:0}}h2 span{{font-weight:400;color:#a1a1aa}}
.changed h2 span{{color:#c026d3}}.new h2 span{{color:#2563eb}}.missing h2 span{{color:#dc2626}}
section div{{display:flex;gap:12px;overflow-x:auto}}figure{{margin:0;flex:1;min-width:280px}}img{{width:100%;border:1px solid #e4e4e7}}
@media (prefers-color-scheme:dark){{body{{background:#18181b;color:#eee}}section{{background:#27272a}}}}</style>
<h1>UI check</h1><p>{len(changed)} changed · {len(new)} new · {len(missing)} missing · {same} the same</p>{''.join(cells) or '<p>Nothing changed.</p>'}"""
open(os.path.join(out, "report.html"), "w").write(page)

for n, share, where in changed: print(f"CHANGED  {n}  ({share:.2f}% · {where})")
for n in new: print(f"NEW      {n}")
for n in missing: print(f"MISSING  {n}")
print(f"summary: {len(changed)} changed, {len(new)} new, {len(missing)} missing, {same} the same")
print(f"report:  {os.path.join(out, 'report.html')}")
