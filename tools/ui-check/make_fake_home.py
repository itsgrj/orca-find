#!/usr/bin/env python3
"""Builds a fake home folder full of worst-case files for the stress screenshots (tools/ui-check.sh).

Long names, names with no spaces, emoji and non-Latin names, one-letter names, empty files, deep folders,
lots of files, huge (sparse) files, old downloads, installers, duplicates and "downloaded from" links.
Ages are set relative to now (created, added and modified), so "3 days ago" reads the same on every run.
Usage: make_fake_home.py <folder>   (the folder is wiped first)
"""
import os, sys, shutil, plistlib, subprocess, random, datetime, ctypes, struct, itertools
from PIL import Image, ImageDraw

home = sys.argv[1]
shutil.rmtree(home, ignore_errors=True)
random.seed(7)
DAY = 86400
# 2 AM today: every run on the same day shows the same times ("Today at 1:58 AM", "3 days ago").
NOW = datetime.datetime.combine(datetime.date.today(), datetime.time(2, 0)).timestamp()

# macOS keeps "date added" and "created" apart from the modified date. Set them too (setattrlist), so the
# fake files have the age they pretend to have and every run looks the same. Each file is a few seconds
# apart, so files never tie and swap places between runs.
_libc = ctypes.CDLL("libc.dylib", use_errno=True)
_tick = itertools.count()
ATTR_CMN_CRTIME, ATTR_CMN_ADDEDTIME = 0x00000200, 0x10000000


class _AttrList(ctypes.Structure):
    _fields_ = [("bitmapcount", ctypes.c_ushort), ("reserved", ctypes.c_uint16), ("commonattr", ctypes.c_uint32),
                ("volattr", ctypes.c_uint32), ("dirattr", ctypes.c_uint32), ("fileattr", ctypes.c_uint32), ("forkattr", ctypes.c_uint32)]


def age(path, days_ago):
    """Created, added and modified `days_ago` days before now (relative to now, so "2 days ago" stays true)."""
    t = int(NOW - days_ago * DAY) - next(_tick) * 7
    os.utime(path, (t, t))
    al = _AttrList(5, 0, ATTR_CMN_CRTIME | ATTR_CMN_ADDEDTIME, 0, 0, 0, 0)
    buf = struct.pack("<qqqq", t, 0, t, 0)
    if _libc.setattrlist(path.encode(), ctypes.byref(al), buf, len(buf), 0) != 0:
        raise OSError(ctypes.get_errno(), f"setattrlist failed for {path}")

LONG = "The complete and unabridged quarterly report on pricing, packaging and every experiment we ran in 2026 FINAL"
UNBREAKABLE = "Screenshot_2026-11-26_at_09.45.12_FINAL_v3_really-final_copy_copy(2)_DO-NOT-DELETE_backup"
EMOJI = "🎉 価格ページ · விலை பக்கம் · صفحة الأسعار 🔥"
PDF = b"%PDF-1.4\n1 0 obj<</Type/Catalog/Pages 2 0 R>>endobj 2 0 obj<</Type/Pages/Kids[3 0 R]/Count 1>>endobj 3 0 obj<</Type/Page/Parent 2 0 R/MediaBox[0 0 612 792]>>endobj\ntrailer<</Root 1 0 R>>\n%%EOF\n"


def put(rel, data=b"", days_ago=0, where_from=None):
    path = os.path.join(home, rel)
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "wb") as f:
        f.write(data)
    if where_from:
        blob = plistlib.dumps(where_from, fmt=plistlib.FMT_BINARY).hex()
        subprocess.run(["xattr", "-wx", "com.apple.metadata:kMDItemWhereFroms", blob, path], check=False)
    age(path, days_ago)
    return path


def png(rel, w, h, days_ago=0, colour=None):
    img = Image.new("RGB", (w, h), colour or tuple(random.randint(30, 220) for _ in range(3)))
    d = ImageDraw.Draw(img)
    for i in range(0, max(w, h), 60):
        d.rectangle([i % w, i % h, i % w + 25, i % h + 25], fill=(255, 255, 255))
    path = os.path.join(home, rel)
    os.makedirs(os.path.dirname(path), exist_ok=True)
    img.save(path)
    age(path, days_ago)


def sparse(rel, size, days_ago=0):
    path = put(rel, b"", days_ago)
    with open(path, "r+b") as f:
        f.truncate(size)
    age(path, days_ago)


# Documents: the names that break layouts.
for name in [LONG, UNBREAKABLE, EMOJI, "A", "日本語の請求書 2026年11月", "Rechnungsübersicht für Geschäftskunden – Großkundenvertrag"]:
    put(f"Documents/{name}.pdf", PDF, days_ago=3)
put("Documents/empty.txt", b"", days_ago=1)
put("Documents/x", b"no extension at all", days_ago=1)
put(f"Documents/{LONG} (1).docx", b"PK\x03\x04fake", days_ago=5)
put(f"Documents/{UNBREAKABLE}.xlsx", b"PK\x03\x04fake", days_ago=5)
put("Documents/.hidden-file", b"hidden", days_ago=1)
deep = "/".join(f"Level {i} folder with a long name" for i in range(12))
put(f"Documents/{deep}/deep file at the bottom.pdf", PDF, days_ago=8)
for n in range(220):
    put(f"Documents/Notes/note {n:03d} {'with a much longer name than usual ' * (n % 3)}.txt", f"note {n}".encode(), days_ago=n % 90)
# Duplicates: same bytes in two places.
for n in range(6):
    blob = (f"duplicate {n} " * 4000).encode()
    put(f"Documents/Copies/{LONG[:60]} {n}.pdf", PDF + blob, days_ago=20)
    put(f"Desktop/{LONG[:60]} {n} copy.pdf", PDF + blob, days_ago=2)

# Pictures: odd shapes and names.
png(f"Pictures/{LONG}.png", 1600, 1000, 2)
png(f"Pictures/{UNBREAKABLE}.png", 1200, 800, 2)
png(f"Pictures/{EMOJI}.png", 800, 800, 2)
png("Pictures/A.png", 600, 400, 2)
png("Pictures/tall.png", 300, 6000, 4)
png("Pictures/wide.png", 6000, 200, 4)
png("Pictures/tiny.png", 8, 8, 4)
for n in range(70):
    png(f"Pictures/Holiday/IMG_{4800 + n}.png", 480, 320 if n % 2 else 640, n % 40)

# Downloads: old ones, installers, screenshots, huge files, with "downloaded from" links.
src = [["https://mail.google.com/mail/u/0/#inbox", "https://mail.google.com/"],
       ["https://www.example-very-long-domain-name-for-testing.com/downloads/2026/11/" + UNBREAKABLE + ".zip"],
       ["https://github.com/someone/some-project/releases/download/v1.2.3/installer.dmg"]]
for n in range(30):
    put(f"Downloads/{LONG[:40 + n]} {n}.pdf", PDF, days_ago=200 + n, where_from=src[n % 3])
put(f"Downloads/{UNBREAKABLE}.zip", b"PK\x05\x06" + b"\0" * 18, days_ago=400, where_from=src[1])
sparse(f"Downloads/{LONG} installer.dmg", 1_800_000_000, days_ago=300)
sparse("Downloads/Xcode_27.2.xip", 12_000_000_000, days_ago=150)
sparse(f"Downloads/{EMOJI}.dmg", 600_000_000, days_ago=120)
for n in range(25):
    png(f"Desktop/Screenshot 2025-{(n % 12) + 1:02d}-{(n % 27) + 1:02d} at 10.{n:02d}.{n:02d}.png", 1440, 900, 120 + n)
png(f"Desktop/{UNBREAKABLE}.png", 1440, 900, 1)
put(f"Desktop/{EMOJI}.txt", "hello".encode(), days_ago=0)

# Music and Movies.
for name in [LONG, UNBREAKABLE, EMOJI, "A"]:
    put(f"Music/{name}.mp3", b"ID3\x03\0\0\0\0\0\0" + b"\0" * 1000, days_ago=30)
sparse(f"Movies/{LONG}.mov", 4_500_000_000, days_ago=60)
sparse("Movies/A.mp4", 900_000_000, days_ago=60)

print(f"fake home ready at {home}")
