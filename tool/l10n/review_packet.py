#!/usr/bin/env python3
"""Build the native-Hausa review packet (BUILD_PLAN 6.6, M-SYS-040).

Everything a worker can read on screen comes from one of two places, and a
native reviewer has to see both together or they will approve half a product:

  * **App strings** — `lib/l10n/app_*.arb`. Written by us, already translated,
    never reviewed by a first-language speaker.
  * **Option labels** — the refdata option lists a worker actually taps
    (`assets/seed/commr_option_lists_seed.json`, superseded after first sync
    by the `/sync/reference` stream). Their `label_ha` is the *only* Hausa a
    choice field can show; without it the tile renders English inside an
    otherwise Hausa screen.

Run:  python3 tool/l10n/review_packet.py

Writes `docs/l10n/hausa_review.csv` (one row per string, a blank column for
the reviewer) and prints coverage. The CSV is committed so the packet handed
to a reviewer, and whatever comes back, are both in the history.
"""

from __future__ import annotations

import csv
import json
import pathlib
import sys

ROOT = pathlib.Path(__file__).resolve().parents[2]
EN_ARB = ROOT / "lib/l10n/app_en.arb"
HA_ARB = ROOT / "lib/l10n/app_ha.arb"
SEED = ROOT / "assets/seed/commr_option_lists_seed.json"
OUT = ROOT / "docs/l10n/hausa_review.csv"

# Strings that are the same word in both languages by design; a reviewer
# should not be asked to "translate" them.
INTENTIONALLY_IDENTICAL = {"appTitle", "languageEnglish", "languageHausa"}


def arb_rows() -> list[dict[str, str]]:
    en = json.loads(EN_ARB.read_text(encoding="utf-8"))
    ha = json.loads(HA_ARB.read_text(encoding="utf-8"))
    rows = []
    for key, english in en.items():
        if key.startswith("@"):
            continue
        current = ha.get(key, "")
        rows.append(
            {
                "source": "app string",
                "id": key,
                "english": english,
                "hausa_current": current,
                "hausa_reviewed": "",
                "note": _note(key, english, current),
            }
        )
    return rows


def _note(key: str, english: str, current: str) -> str:
    if not current:
        return "MISSING"
    if current == english and key not in INTENTIONALLY_IDENTICAL:
        return "same as English — check"
    # Hausa runs ~20% longer; anything already far longer is a layout risk on
    # a 5-inch screen (M-SYS-041).
    if english and len(current) > len(english) * 1.5:
        return f"{round(len(current) / len(english) * 100)}% of English — check layout"
    return ""


def option_rows() -> list[dict[str, str]]:
    doc = json.loads(SEED.read_text(encoding="utf-8"))
    rows = []
    for option_list in doc["lists"]:
        for item in option_list["items"]:
            current = item.get("label_ha") or ""
            rows.append(
                {
                    "source": f"option list: {option_list['code']}",
                    "id": item["code"],
                    "english": item["label_en"],
                    "hausa_current": current,
                    "hausa_reviewed": "",
                    "note": "MISSING" if not current else "",
                }
            )
    return rows


def main() -> int:
    rows = arb_rows() + option_rows()
    OUT.parent.mkdir(parents=True, exist_ok=True)
    with OUT.open("w", newline="", encoding="utf-8") as handle:
        writer = csv.DictWriter(
            handle,
            fieldnames=[
                "source",
                "id",
                "english",
                "hausa_current",
                "hausa_reviewed",
                "note",
            ],
        )
        writer.writeheader()
        writer.writerows(rows)

    strings = [r for r in rows if r["source"] == "app string"]
    options = [r for r in rows if r["source"] != "app string"]
    translated = [r for r in options if r["hausa_current"]]
    print(f"wrote {OUT.relative_to(ROOT)} — {len(rows)} rows")
    print(f"  app strings:   {len(strings)} ({sum(1 for r in strings if r['note'])} flagged)")
    print(
        f"  option labels: {len(options)} "
        f"({len(translated)} with Hausa, {len(options) - len(translated)} missing)"
    )
    return 0


if __name__ == "__main__":
    sys.exit(main())
