#!/usr/bin/env python3
"""Do the bundled fonts actually carry Hausa?

    python3 tool/hausa_glyph_audit.py          # audit; non-zero exit on a gap
    python3 tool/hausa_glyph_audit.py --list   # print every checked codepoint

WHY THIS EXISTS
---------------
Until the UI revamp the app bundled no fonts at all. System Roboto was chosen
deliberately (see lib/core/theme/app_theme.dart): it covers the Hausa Boko
hooked consonants — ɓ ɗ ƙ and their capitals — at zero APK cost. Bundling a
designer-chosen font silently gives that guarantee up. A font that renders
English beautifully and turns `ƙananan hukumomi` into tofu boxes is not a
styling regression; it makes half the app unreadable to the people it is for,
and nothing in the widget tests would catch it because they assert on strings,
not on whether a glyph exists.

So this is a gate, not a report.

THE TWO ROLES A FONT CAN HAVE
-----------------------------
`text`      carries localized prose, so it must map every letter below.
`numeric`   is restricted to digits, identifiers and codes — never a localized
            string — so it only has to map ASCII digits and punctuation.

JetBrains Mono is `numeric` because it genuinely cannot do the other job: it
maps 976 codepoints and none of the six hooked letters. That is fine for a tally
total or a build id, and a disaster for a sentence. The restriction is enforced
in code by test/core/mono_usage_test.dart, which keeps the mono text styles out
of every file that is not on its allowlist. This audit and that test are two
halves of one rule: this one says the font cannot render Hausa, that one says
nothing Hausa is ever routed to the font.

HOW IT CAN BE WRONG
-------------------
It reads `cmap` only, so it answers "is this codepoint mapped to a glyph" and
not "is the glyph any good". A font could map ɓ to an empty outline and pass.
That has to be caught by looking at a screen, which is what the Hausa checkpoint
in docs/PILOT_CHECKLIST.md is for.

It parses cmap formats 4 and 12, which is what these fonts use. A font shipping
only a format 6 or 13 subtable would read as covering nothing and fail loudly
rather than pass silently.
"""

from __future__ import annotations

import argparse
import struct
import sys
from pathlib import Path

# The Hausa Boko letters that are absent from many Latin fonts, plus the
# apostrophe in ʼy. Sourced from the alphabet, not from the current ARB files:
# a string that does not exist in app_ha.arb today may exist tomorrow.
HAUSA = {
    0x0253: "ɓ  LATIN SMALL LETTER B WITH HOOK",
    0x0257: "ɗ  LATIN SMALL LETTER D WITH HOOK",
    0x0199: "ƙ  LATIN SMALL LETTER K WITH HOOK",
    0x0181: "Ɓ  LATIN CAPITAL LETTER B WITH HOOK",
    0x018A: "Ɗ  LATIN CAPITAL LETTER D WITH HOOK",
    0x0198: "Ƙ  LATIN CAPITAL LETTER K WITH HOOK",
    0x02BC: "ʼ  MODIFIER LETTER APOSTROPHE (ʼy)",
    0x2019: "’  RIGHT SINGLE QUOTATION MARK (’y variant)",
}

# Western Arabic numerals and the separators a count or an id needs.
NUMERIC = {cp: chr(cp) for cp in list(range(0x30, 0x3A)) + [0x25, 0x2E, 0x2C, 0x2D, 0x2F, 0x3A]}

# role -> required set. Keyed by the filename in assets/fonts/.
POLICY = {
    "Inter.ttf": ("text", {**HAUSA, **NUMERIC}),
    "JetBrainsMono.ttf": ("numeric", NUMERIC),
}


def coverage(path: Path) -> set[int]:
    """Every codepoint the font's cmap maps, from formats 4 and 12."""
    data = path.read_bytes()
    num_tables = struct.unpack(">H", data[4:6])[0]
    cmap_off = None
    for i in range(num_tables):
        rec = 12 + i * 16
        tag, _, off, _ = struct.unpack(">4sIII", data[rec:rec + 16])
        if tag == b"cmap":
            cmap_off = off
            break
    if cmap_off is None:
        raise SystemExit(f"{path}: no cmap table — not a usable font")

    n_enc = struct.unpack(">H", data[cmap_off + 2:cmap_off + 4])[0]
    covered: set[int] = set()
    for i in range(n_enc):
        rec = cmap_off + 4 + i * 8
        _, _, sub_off = struct.unpack(">HHI", data[rec:rec + 8])
        sub = cmap_off + sub_off
        fmt = struct.unpack(">H", data[sub:sub + 2])[0]

        if fmt == 4:
            seg_x2 = struct.unpack(">H", data[sub + 6:sub + 8])[0]
            seg = seg_x2 // 2
            ends = struct.unpack(">%dH" % seg, data[sub + 14:sub + 14 + seg_x2])
            starts_off = sub + 16 + seg_x2
            starts = struct.unpack(">%dH" % seg, data[starts_off:starts_off + seg_x2])
            for s, e in zip(starts, ends):
                if s != 0xFFFF:
                    covered.update(range(s, e + 1))

        elif fmt == 12:
            n_groups = struct.unpack(">I", data[sub + 12:sub + 16])[0]
            for g in range(n_groups):
                go = sub + 16 + g * 12
                sc, ec, _ = struct.unpack(">III", data[go:go + 12])
                covered.update(range(sc, ec + 1))

    return covered


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--list", action="store_true", help="print every codepoint")
    ap.add_argument("--fonts", default="assets/fonts", help="font directory")
    args = ap.parse_args()

    root = Path(__file__).resolve().parent.parent
    font_dir = root / args.fonts
    if not font_dir.is_dir():
        print(f"No font directory at {font_dir} — nothing bundled, nothing to audit.")
        return 0

    failed = False
    seen = set()
    for path in sorted(font_dir.glob("*.ttf")):
        seen.add(path.name)
        if path.name not in POLICY:
            print(f"REFUSE  {path.name}: bundled but has no role in POLICY. Add one "
                  f"— a font nobody classified is a font nobody checked.")
            failed = True
            continue

        role, required = POLICY[path.name]
        cov = coverage(path)
        missing = {cp: n for cp, n in required.items() if cp not in cov}
        verdict = "OK    " if not missing else "FAIL  "
        print(f"{verdict}{path.name}  role={role}  ({len(cov)} codepoints mapped)")

        if args.list:
            for cp, name in sorted(required.items()):
                print(f"          {'ok  ' if cp in cov else 'MISS'}  U+{cp:04X}  {name}")

        for cp, name in sorted(missing.items()):
            print(f"          MISSING  U+{cp:04X}  {name}")
        if missing:
            failed = True

    for name in POLICY:
        if name not in seen:
            print(f"NOTE    {name} is in POLICY but not present in {font_dir}.")

    print()
    print("FAIL — a bundled font cannot render what it is asked to."
          if failed else "All bundled fonts cover their role.")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
