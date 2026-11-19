#!/usr/bin/env python3
"""
Regenerate every branded asset from the four master files in `source/`.

    python3 tool/brand/generate_brand_assets.py

**Nothing here runs on a device or in CI, and the app gains no dependency for it.**
Pillow is a build-time tool borrowed from whatever Python is to hand — the backend's
venv has it (`../smart_comm-r/.venv/bin/python`). Every output is committed, so a
clone builds without ever running this; it exists so the next person can change the
mark and get all twenty-odd files back consistently, instead of hand-resizing in an
image editor and quietly ending up with a 47×48 icon.

The masters are vendored under `source/` on purpose. They arrived in a Downloads
folder, which is not a place a build can depend on, and they live outside `assets/`
so Flutter never bundles them — only the small derived files in `assets/brand/` ship.

--- What gets made, and why it is shaped the way it is -------------------------

**Launcher icon.** minSdk is 26, so adaptive icons are available on every device this
app supports and are the only ones worth designing for: OEM launchers on the target
fleet (Tecno, Infinix) mask aggressively, and a design that survives a circle, a
squircle and a teardrop has to be a full-bleed background with the mark well inside
the safe zone. So the background is flat brand navy and the foreground is the mark in
white — sized against the *visible circle* rather than the canvas, which is the part
that is easy to get wrong and only obvious once it is on a home screen.

The legacy square PNGs are still emitted because a handful of launchers and the
recents screen ignore the adaptive XML. They are the same composition, so a device
that falls back does not get a different logo.

A `monochrome` layer ships too, which is what Android 13's themed icons tint. Without
it a themed-icon launcher draws the *legacy* icon and the home screen looks broken in
one app out of thirty.

**Splash.** Two eras, one look. API 31+ uses the platform SplashScreen API, where the
icon lives in a 288dp canvas with only the inner 192dp reliably visible — so the mark
is drawn at 2/3 and the rest is padding, not decoration. API 26–30 gets the old
windowBackground drawable. Both sit on the same navy as the Flutter splash that
follows them, which is the whole trick: the handoff has nothing to flash.

**Flutter assets.** Two files, and the split is a design decision rather than a
packaging one.

The *lockup* is the official signature and goes where there is room for it — the sign
-in screen. The *mark alone* goes on the splash, because the lockup bakes its tagline
into pixels: at the ~300dp a phone gives it, "MOBILIZE • MONITOR • REPORT" renders
about four device-pixels tall, which is not small type, it is texture. Worse, it is
frozen in English in an app that ships in Hausa. So the splash draws the mark and sets
the name and tagline as real text — legible, localized, and readable by TalkBack.

Both are emitted at 1024w/512px. The 2048w masters are four times the bytes for art
never drawn above ~320dp, and this phase has already spent 0.4 MB of APK on a plugin.
"""

from __future__ import annotations

import sys
from pathlib import Path

try:
    from PIL import Image
except ImportError:  # pragma: no cover - a developer's machine, not CI
    sys.exit(
        "Pillow is needed to regenerate brand assets, and only for that.\n"
        "Try:  ../smart_comm-r/.venv/bin/python tool/brand/generate_brand_assets.py"
    )

ROOT = Path(__file__).resolve().parents[2]
SRC = Path(__file__).resolve().parent / "source"
RES = ROOT / "android/app/src/main/res"
FLUTTER_ASSETS = ROOT / "assets/brand"

#: Sampled from the master artwork rather than typed from a brand deck — the deck is
#: not what ships. `#06255E` is the flat navy behind the on-navy mark; the mark itself
#: carries a subtle navy gradient which flattens to the same family.
NAVY = (0x06, 0x25, 0x5E)

#: Density buckets, as multiples of mdpi. Every raster below is generated for all
#: five; a missing bucket makes Android upscale the next one down and the mark goes
#: soft on exactly the cheap high-density screens this app targets.
DENSITIES = {"mdpi": 1, "hdpi": 1.5, "xhdpi": 2, "xxhdpi": 3, "xxxhdpi": 4}

#: How much of the 108dp adaptive canvas the mark occupies.
#:
#: The number that matters is not the canvas, it is the **visible circle**: a launcher
#: mask reveals only the inner 72dp, so a mark at 60% of 108dp fills 90% of what anyone
#: actually sees and reads as a ring jammed against the rim. That is what shipped on
#: the first attempt, and it looked cramped on the device in a way it never looked in
#: the file.
#:
#: 46% puts the mark at ~50dp inside a 72dp circle — roughly 70% of the visible area,
#: which is where a logo on a coloured plate wants to sit. It also survives a squircle
#: and a teardrop, whose corners eat more than a circle does.
FOREGROUND_CONTENT = 0.46

#: The legacy square is unmasked on most launchers and circle-masked on a few. Larger
#: than the adaptive foreground because there is no 108dp bleed to lose, but still
#: short of the edge so a circle mask has something to cut into.
LEGACY_CONTENT = 0.58

#: Android 12+ draws the splash icon in a 288dp canvas and only guarantees the inner
#: 192dp. Two thirds exactly.
SPLASH_CANVAS_DP = 288
SPLASH_CONTENT = 192 / 288


def white_mark() -> Image.Image:
    """The C-mark, recoloured white, cropped to its own ink.

    Cropping matters more than it looks: the master has ~12% of empty canvas around
    the mark, and compositing it uncropped would silently shrink every icon by that
    much *again* on top of the safe-zone inset, leaving a small logo in a big navy
    field on every home screen.
    """
    mark = Image.open(SRC / "comm-r-icon-1024.png").convert("RGBA")
    alpha = mark.getchannel("A")
    white = Image.new("RGBA", mark.size, (255, 255, 255, 255))
    white.putalpha(alpha)
    return white.crop(alpha.getbbox())


def fit_centred(mark: Image.Image, canvas: int, content: float) -> Image.Image:
    """Scale `mark` to `content` of `canvas` by its longest side and centre it."""
    target = max(1, int(round(canvas * content)))
    scale = target / max(mark.size)
    size = (max(1, round(mark.width * scale)), max(1, round(mark.height * scale)))
    resized = mark.resize(size, Image.LANCZOS)
    out = Image.new("RGBA", (canvas, canvas), (0, 0, 0, 0))
    out.paste(resized, ((canvas - size[0]) // 2, (canvas - size[1]) // 2), resized)
    return out


def write(image: Image.Image, path: Path) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    image.save(path, "PNG", optimize=True)
    print(f"  {path.relative_to(ROOT)}  {path.stat().st_size // 1024} KB")


def generate_launcher_icons(mark: Image.Image) -> None:
    print("launcher icon")
    for bucket, factor in DENSITIES.items():
        # Adaptive foreground: 108dp canvas, transparent, mark in the safe zone.
        canvas = int(round(108 * factor))
        write(
            fit_centred(mark, canvas, FOREGROUND_CONTENT),
            RES / f"mipmap-{bucket}/ic_launcher_foreground.png",
        )
        # Monochrome: identical geometry. Android 13 tints by alpha, so the colour
        # here is irrelevant — the shape is the whole payload.
        write(
            fit_centred(mark, canvas, FOREGROUND_CONTENT),
            RES / f"mipmap-{bucket}/ic_launcher_monochrome.png",
        )
        # Legacy square: navy plate, mark on top.
        legacy_px = int(round(48 * factor))
        plate = Image.new("RGBA", (legacy_px, legacy_px), NAVY + (255,))
        plate.alpha_composite(fit_centred(mark, legacy_px, LEGACY_CONTENT))
        write(plate, RES / f"mipmap-{bucket}/ic_launcher.png")


def generate_splash(mark: Image.Image) -> None:
    print("splash icon")
    for bucket, factor in DENSITIES.items():
        canvas = int(round(SPLASH_CANVAS_DP * factor))
        write(
            fit_centred(mark, canvas, SPLASH_CONTENT),
            RES / f"drawable-{bucket}/splash_mark.png",
        )


def generate_flutter_assets(mark: Image.Image) -> None:
    print("flutter assets")
    lockup = Image.open(SRC / "comm-r-logo-white-2048w.png").convert("RGBA")
    lockup = lockup.crop(lockup.getchannel("A").getbbox())
    width = 1024
    height = max(1, round(lockup.height * width / lockup.width))
    write(
        lockup.resize((width, height), Image.LANCZOS),
        FLUTTER_ASSETS / "commr_lockup_white.png",
    )
    # The mark on its own, square and centred, so Flutter can place it at exactly the
    # fraction of the screen the native splash used and the handoff has nothing to
    # move. Square rather than cropped-to-ink for that reason: a cropped mark would
    # need the same trimming maths repeated on the Dart side to line up.
    side = 512
    square = Image.new("RGBA", (side, side), (0, 0, 0, 0))
    scale = side / max(mark.size)
    size = (round(mark.width * scale), round(mark.height * scale))
    resized = mark.resize(size, Image.LANCZOS)
    square.paste(resized, ((side - size[0]) // 2, (side - size[1]) // 2), resized)
    write(square, FLUTTER_ASSETS / "commr_mark_white.png")


def main() -> None:
    missing = [n for n in ("comm-r-icon-1024.png", "comm-r-logo-white-2048w.png")
               if not (SRC / n).exists()]
    if missing:
        sys.exit(f"missing master artwork in {SRC}: {', '.join(missing)}")
    mark = white_mark()
    print(f"mark cropped to {mark.size[0]}×{mark.size[1]}")
    generate_launcher_icons(mark)
    generate_splash(mark)
    generate_flutter_assets(mark)
    print("done — commit the generated files; the build never runs this script")


if __name__ == "__main__":
    main()
