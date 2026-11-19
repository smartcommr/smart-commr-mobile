#!/usr/bin/env python3
"""The sunlight test from docs/DESIGN_SYSTEM.md §6, run on real screenshots.

    python3 tool/sunlight_test.py shot.png [shot2.png ...]

WHY THIS EXISTS
---------------
§6 asks for a check no CI can do: "max brightness + 50% grey overlay simulation
— everything still legible". It has always been a thing a person does by
holding a handset outside, which means in practice it is the check that gets
skipped, and it is the one that matters most for this app. Every other rule in
the design system is downstream of the fact that the screen is read at noon.

This does not replace standing in the sun. What it does is make the *arithmetic*
part repeatable: veiling glare adds a roughly uniform luminance to everything a
screen emits, which compresses contrast — a pair that measures 8:1 indoors can
fall under 3:1 behind a bright reflection. That part is computable from a
screenshot, and it is the part that decides whether text survives.

THE MODEL
---------
§6 specifies a "50% grey overlay", which is an alpha blend toward mid-grey:
c' = (1-a)*c + a*128. That is what this implements, and `--glare` is `a`.

It is worth recording why it is a blend and not an addition, because addition is
the more physical description — reflected daylight is added light, so what the
eye receives is L_emitted + L_reflected. Implemented that way, the check is
unusable as a gate: at 50% additive glare **pure black on pure white measures
3.95:1**, so nothing at all clears a 4.5 floor and every screen "fails"
identically. The blend is the gentler, and here the more useful, model: it
preserves the ordering between screens, so a pair that fails under it is
genuinely worse than its neighbours rather than merely subject to the same
physics as everything else.

The consequence worth knowing is unintuitive either way: glare destroys
low-contrast grey-on-grey first, long before it touches near-black on light.
Which is exactly why §1 says "no grey-on-grey", and why `text/tertiary` was
refused for body copy.

HOW IT CAN BE WRONG
-------------------
It reads a PNG, so it measures what the framebuffer holds, not what the panel
emits: it knows nothing about the actual backlight, the polariser, an
anti-reflective coating, or a scratched screen protector. It samples the two
dominant tones in a band and treats them as a foreground/background pair, which
is right for text on a flat surface and wrong for text over an image. Treat a
pass as "the arithmetic does not rule it out", never as "verified in the field".
"""

from __future__ import annotations

import argparse
import struct
import sys
import zlib
from pathlib import Path


# ---------------------------------------------------------------- png reading

def read_png(path: Path) -> tuple[int, int, list[tuple[int, int, int]]]:
    """Minimal PNG decoder for 8-bit RGB/RGBA, non-interlaced."""
    data = path.read_bytes()
    if data[:8] != b"\x89PNG\r\n\x1a\n":
        raise SystemExit(f"{path}: not a PNG")
    pos, idat, w, h, channels = 8, bytearray(), 0, 0, 0
    while pos < len(data):
        (length,) = struct.unpack(">I", data[pos:pos + 4])
        ctype = data[pos + 4:pos + 8]
        body = data[pos + 8:pos + 8 + length]
        if ctype == b"IHDR":
            w, h, depth, colour = struct.unpack(">IIBB", body[:10])
            if depth != 8 or colour not in (2, 6):
                raise SystemExit(f"{path}: only 8-bit RGB/RGBA supported")
            channels = 3 if colour == 2 else 4
        elif ctype == b"IDAT":
            idat += body
        elif ctype == b"IEND":
            break
        pos += 12 + length

    raw = zlib.decompress(bytes(idat))
    stride = w * channels
    out: list[tuple[int, int, int]] = []
    prev = bytearray(stride)
    i = 0
    for _ in range(h):
        f = raw[i]; i += 1
        line = bytearray(raw[i:i + stride]); i += stride
        for x in range(stride):
            a = line[x - channels] if x >= channels else 0
            b = prev[x]
            c = prev[x - channels] if x >= channels else 0
            if f == 1:   line[x] = (line[x] + a) & 0xFF
            elif f == 2: line[x] = (line[x] + b) & 0xFF
            elif f == 3: line[x] = (line[x] + (a + b) // 2) & 0xFF
            elif f == 4:
                p = a + b - c
                pa, pb, pc = abs(p - a), abs(p - b), abs(p - c)
                pr = a if (pa <= pb and pa <= pc) else (b if pb <= pc else c)
                line[x] = (line[x] + pr) & 0xFF
        for x in range(0, stride, channels):
            out.append((line[x], line[x + 1], line[x + 2]))
        prev = line
    return w, h, out


# ------------------------------------------------------------------ contrast

def rel_lum(rgb: tuple[float, float, float]) -> float:
    def f(c: float) -> float:
        c /= 255.0
        return c / 12.92 if c <= 0.03928 else ((c + 0.055) / 1.055) ** 2.4
    r, g, b = (f(v) for v in rgb)
    return 0.2126 * r + 0.7152 * g + 0.0722 * b


def contrast(a: tuple[float, float, float], b: tuple[float, float, float]) -> float:
    la, lb = rel_lum(a), rel_lum(b)
    hi, lo = max(la, lb), min(la, lb)
    return (hi + 0.05) / (lo + 0.05)


def with_glare(rgb: tuple[int, int, int], glare: float) -> tuple[float, float, float]:
    """Blend toward mid-grey — §6's "50% grey overlay"."""
    return tuple((1.0 - glare) * v + glare * 128.0 for v in rgb)


# ------------------------------------------------------------------ sampling

def bands(pixels, w, h, count=48, skip_top=0.045, skip_bottom=0.04):
    """Split the image into horizontal bands and yield each one's pixels.

    The system status bar and navigation bar are excluded. They are drawn by
    Android, not by this app, and on this handset the status bar is mid-grey
    icons on a light grey ground — which fails the test on its own and would
    mask every real finding underneath it. What the app *does* control there is
    `systemOverlayStyle`, which is checked by reading the theme, not a
    screenshot.
    """
    y0, y1 = int(h * skip_top), int(h * (1 - skip_bottom))
    step = max(1, (y1 - y0) // count)
    for top in range(y0, y1, step):
        rows = pixels[top * w:min((top + step) * w, len(pixels))]
        if rows:
            yield top, rows


def dominant_pair(rows):
    """The band's background (most common tone) and its darkest ink."""
    hist: dict[tuple[int, int, int], int] = {}
    for p in rows:
        q = (p[0] // 8 * 8, p[1] // 8 * 8, p[2] // 8 * 8)
        hist[q] = hist.get(q, 0) + 1
    bg = max(hist.items(), key=lambda kv: kv[1])
    if bg[1] / len(rows) < 0.25:
        return None                      # too busy to be text on a flat ground
    ink = min((p for p in hist if hist[p] >= 12), key=rel_lum, default=None)
    if ink is None or contrast(ink, bg[0]) < 1.6:
        return None                      # nothing that reads as ink
    return ink, bg[0]


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("shots", nargs="+")
    ap.add_argument("--glare", type=float, default=0.5,
                    help="grey-overlay alpha, as in §6's 50%% (default 0.5)")
    ap.add_argument("--floor", type=float, default=4.5,
                    help="contrast a text pair must still clear under glare")
    args = ap.parse_args()

    worst_overall = None
    failed = False

    for name in args.shots:
        path = Path(name)
        w, h, px = read_png(path)
        rows_checked, worst = 0, None
        for top, rows in bands(px, w, h):
            pair = dominant_pair(rows)
            if not pair:
                continue
            ink, bg = pair
            before = contrast(ink, bg)
            after = contrast(with_glare(ink, args.glare), with_glare(bg, args.glare))
            rows_checked += 1
            if worst is None or after < worst[0]:
                worst = (after, before, ink, bg, top)

        if worst is None:
            print(f"{path.name}: no text-like bands found")
            continue
        after, before, ink, bg, top = worst
        ok = after >= args.floor
        if not ok:
            failed = True
        hexs = lambda c: "#%02x%02x%02x" % tuple(int(v) for v in c)
        print(f"{'PASS' if ok else 'FAIL'}  {path.name:22} bands={rows_checked:3}  "
              f"worst pair {hexs(ink)} on {hexs(bg)} at y={top}: "
              f"{before:5.2f}:1 indoors -> {after:5.2f}:1 under glare")
        if worst_overall is None or after < worst_overall:
            worst_overall = after

    print()
    print(f"grey overlay = {args.glare:.0%}; floor = {args.floor}:1")
    print(f"worst across all screens: {worst_overall:.2f}:1"
          if worst_overall else "nothing measured")
    print("FAIL — a text pair drops below the floor under glare." if failed
          else "All sampled text pairs stay legible under simulated glare.")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
