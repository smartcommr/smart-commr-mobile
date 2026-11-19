#!/usr/bin/env python3
"""Licence audit for everything that ships to a handset (BUILD_PLAN 12.5).

    python3 tool/licence_audit.py            # audit; non-zero exit on a refusal
    python3 tool/licence_audit.py --list     # print every package and verdict

WHY THIS EXISTS, AND WHY IT IS A GATE RATHER THAN A REPORT
----------------------------------------------------------
SMART CoMM-R is distributed as source for organizations to build and self-host,
so the licence of anything compiled into the APK is the licence those
organizations inherit. A copyleft dependency arriving by accident — three levels
down a transitive graph, in a package added for one boolean — changes what a
ministry can legally do with a build of this app, and it does so silently.

That is not hypothetical here. Phase 11.2b turned down `battery_plus` for
~15 lines of Kotlin, and one of the three packages it would have pulled in was
`upower`, a Linux DBus library under **MPL-2.0** — which would have been the only
non-permissive licence in the tree. The decision was recorded at the time with
"12.5's licence audit as a gate". This is that gate. It would have caught it.

WHAT IT CHECKS
--------------
The **shipping closure**: the root's non-dev dependencies and everything
reachable from them. A package reachable only from `dev_dependencies` (the test
and codegen toolchain) is reported but never fails the build — it is not in the
APK, and holding build tooling to the distribution's licence terms would be
theatre.

Licences are read from the text in the pub cache rather than from a metadata
field, because pub has no licence field to read: pubspec.yaml does not carry one,
so the file on disk is the only statement there is.

HOW IT CAN BE WRONG, STATED PLAINLY
-----------------------------------
Matching licence text is a heuristic. This errs toward failing:

* a licence it cannot identify is a **refusal**, not a pass, so a new licence
  variant stops the build and asks a person to look rather than sailing through;
* a package with no licence file at all is a refusal for the same reason;
* it reads the *file*, so a package licensed one way and containing another
  project's licence text is classified wrongly. Nothing automated fixes that.

It also says nothing about the **native** code a plugin vendors — a Flutter plugin
is a Dart package whose Android half may bundle a prebuilt `.aar`, and the LICENSE
at the root of the Dart package is not necessarily the licence of that binary.
`sqlcipher_flutter_libs` is the case in point (SQLCipher itself is BSD-style, and
that is a fact about SQLCipher, not something this script established).
"""

from __future__ import annotations

import argparse
import json
import os
import re
import subprocess
import sys
from pathlib import Path

# Permissive licences an organization can build, ship and relicense from without
# inheriting obligations. Ordered most specific first: BSD-3 contains BSD-2's
# text, and Apache-2.0 mentions MIT nowhere but many files carry both.
ALLOWED = {
    "Apache-2.0": [
        "Licensed under the Apache License, Version 2.0",
        "Apache License\n                           Version 2.0",
    ],
    "BSD-3-Clause": [
        "Neither the name of",
        "endorse or promote products derived",
    ],
    "BSD-2-Clause": [
        "Redistribution and use in source and binary forms",
    ],
    # MUST stay above MIT. The OFL opens with MIT's marker phrase verbatim
    # ("Permission is hereby granted, free of charge, to any person obtaining a
    # copy of the Font Software..."), so with MIT first every OFL font is
    # reported as MIT — passing, but mislabelled, which is the failure mode the
    # "how it can be wrong" note above warns about.
    #
    # Added for the bundled fonts (Inter, JetBrains Mono) in the UI revamp. The
    # OFL is permissive over the *software that embeds the font*: it imposes no
    # obligation on this app's source, and a self-hosting organization inherits
    # nothing beyond keeping the notice with the font files. Its two real terms
    # — don't sell the font standalone, keep the copyright and licence with it —
    # are satisfied by assets/licences/ plus the LicenseRegistry entry in
    # main.dart. See check_bundled_fonts() below.
    "OFL-1.1": [
        "SIL OPEN FONT LICENSE Version 1.1",
        "This Font Software is licensed under the SIL Open Font License",
    ],
    "MIT": [
        "Permission is hereby granted, free of charge",
    ],
    "ISC": [
        "Permission to use, copy, modify, and/or distribute this software",
    ],
    "Zlib": [
        "This software is provided 'as-is', without any express or implied",
    ],
    "Unlicense": [
        "This is free and unencumbered software released into the public domain",
    ],
    "CC0-1.0": [
        "CC0 1.0 Universal",
    ],
}

# Named so a refusal can say *which* copyleft licence it found rather than only
# "unrecognised". Anything not in ALLOWED is refused whether or not it is here.
REFUSED = {
    "MPL-2.0": ["Mozilla Public License Version 2.0"],
    "AGPL-3.0": ["GNU AFFERO GENERAL PUBLIC LICENSE"],
    "GPL-3.0": ["GNU GENERAL PUBLIC LICENSE\n                       Version 3"],
    "GPL-2.0": ["GNU GENERAL PUBLIC LICENSE\n                       Version 2"],
    "LGPL": ["GNU LESSER GENERAL PUBLIC LICENSE"],
    "SSPL": ["Server Side Public License"],
    "CC-BY-NC": ["Attribution-NonCommercial"],
}

# Packages that come from the Flutter SDK rather than from pub, so there is no
# cache directory to read. The whole SDK is BSD-3-Clause (LICENSE at its root).
SDK_PACKAGES = {"flutter", "flutter_localizations", "flutter_test", "sky_engine",
                "flutter_web_plugins", "flutter_driver", "integration_test",
                "flutter_localizations_web", "fuchsia_remote_debug_protocol"}

# Packages in the dependency graph that are NOT in the Android artifact, with the
# evidence for each. Printed on every run rather than silently skipped: an
# exemption nobody sees is indistinguishable from a licence nobody checked.
#
# An entry needs a re-runnable measurement, not an argument. The reasoning that
# *sounds* right here is wrong, which is exactly why: the generated
# `dart_plugin_registrant.dart` is one file for every platform and reaches the
# Linux plugin through a runtime `if (Platform.isLinux)`, not a compile-time
# constant — so "tree-shaking drops it" is a claim about the AOT compiler, and it
# has to be checked against a built APK rather than assumed.
#
# This set must only ever shrink.
EXEMPT = {
    "nm": "MPL-2.0. Reached only from connectivity_plus's Linux implementation "
          "(connectivity_plus_linux.dart). Absent from the arm64-v8a release "
          "snapshot — measured 2026-08-03, see the note below.",
    "dbus": "MPL-2.0. Pulled in by `nm` alone, same measurement.",
}

# How the exemptions above were established, so the next person can redo it
# rather than trust it:
#
#     unzip -o build/app/outputs/flutter-apk/app-arm64-v8a-release.apk \
#       lib/arm64-v8a/libapp.so
#     strings -a lib/arm64-v8a/libapp.so | grep -c org.freedesktop.NetworkManager
#
# That returns 0, while a control string the app certainly contains
# (`sync_run_started`, one of DiagLog's event codes) returns 1 — so the search
# works on that binary and the absence means something. `nm` cannot speak to
# NetworkManager without that interface name, so its absence is the signal.
#
# What this does NOT establish: absence of a string is strong evidence, not proof.
# And it says nothing about any other platform — a Linux build of this app WOULD
# carry MPL-2.0 code. That is fine and worth stating rather than hiding: MPL-2.0
# is file-level copyleft, so the obligation would be to publish modifications to
# those files, and this project modifies neither.


def pub_cache() -> Path:
    if env := os.environ.get("PUB_CACHE"):
        return Path(env)
    return Path.home() / ".pub-cache"


def deps_graph() -> dict:
    out = subprocess.run(
        ["flutter", "pub", "deps", "--json"],
        capture_output=True, text=True, check=True,
    ).stdout
    # `flutter pub deps` may print tool chatter before the JSON object.
    return json.loads(out[out.index("{"):])


def shipping_closure(graph: dict) -> tuple[set[str], set[str]]:
    """Returns (ships, dev_only) package names."""
    by_name = {p["name"]: p for p in graph["packages"]}
    root = by_name[graph["root"]]

    # The root's own `dependencies` list is its non-dev deps; dev ones are the
    # packages marked kind 'dev'. Walking from the former gives what ships.
    dev_roots = {p["name"] for p in graph["packages"] if p.get("kind") == "dev"}

    ships: set[str] = set()
    stack = [d for d in root.get("dependencies", []) if d not in dev_roots]
    while stack:
        name = stack.pop()
        if name in ships:
            continue
        ships.add(name)
        stack.extend(by_name.get(name, {}).get("dependencies", []))

    everything = set(by_name) - {graph["root"]}
    return ships, everything - ships


def licence_text(name: str, version: str) -> str | None:
    if name in SDK_PACKAGES:
        # Read the SDK's own LICENSE so this is a fact from disk rather than an
        # assumption baked into the script.
        flutter = subprocess.run(["which", "flutter"], capture_output=True,
                                 text=True).stdout.strip()
        if flutter:
            root = Path(flutter).resolve().parent.parent
            for candidate in (root / "LICENSE", root / "LICENSE.txt"):
                if candidate.is_file():
                    return candidate.read_text(errors="replace")
        return None

    base = pub_cache() / "hosted" / "pub.dev" / f"{name}-{version}"
    for stem in ("LICENSE", "LICENCE", "LICENSE.txt", "LICENSE.md", "COPYING"):
        path = base / stem
        if path.is_file():
            return path.read_text(errors="replace")
    return None


def classify(text: str | None) -> tuple[str | None, str]:
    """Returns (licence name, verdict) where verdict is 'allowed' or 'refused'."""
    if not text:
        return None, "refused"

    # Collapse runs of whitespace: the ASCII-art headers in the GNU and Apache
    # texts are indented differently by different packagers.
    flat = re.sub(r"\s+", " ", text)

    for licence, markers in REFUSED.items():
        if any(re.sub(r"\s+", " ", m) in flat for m in markers):
            return licence, "refused"
    for licence, markers in ALLOWED.items():
        if any(re.sub(r"\s+", " ", m) in flat for m in markers):
            return licence, "allowed"
    return None, "refused"


def check_bundled_fonts(verbose: bool) -> list[str]:
    """Fonts ship in the APK but are not pub packages, so nothing above sees them.

    That was a hole in this gate rather than a decision. The docstring at the
    top of this file says the licence of anything compiled into the APK is what
    self-hosting organizations inherit — and a .ttf declared under `fonts:` in
    pubspec.yaml is compiled into the APK just as surely as a Dart package is,
    while living nowhere in the dependency graph.

    The rule enforced here is deliberately blunt: every font in assets/fonts/
    must have a licence file in assets/licences/ named after it, and that file
    must classify as permissive by the same ALLOWED table everything else uses.
    A font with no licence beside it is a refusal, exactly as a package with no
    LICENSE is.

    This does not check that the licence is the *right* one for that font —
    same limitation stated at the top of the file, for the same reason.
    """
    root = Path(__file__).resolve().parent.parent
    font_dir = root / "assets" / "fonts"
    lic_dir = root / "assets" / "licences"
    if not font_dir.is_dir():
        return []

    failures = []
    for font in sorted(font_dir.glob("*.*")):
        if font.suffix.lower() not in {".ttf", ".otf", ".ttc"}:
            continue
        candidates = list(lic_dir.glob(f"{font.stem}-*")) if lic_dir.is_dir() else []
        if not candidates:
            failures.append(
                f"{font.name} — no licence file in assets/licences/ "
                f"(expected {font.stem}-OFL.txt or similar)")
            continue

        text = candidates[0].read_text(encoding="utf-8", errors="replace")
        licence, verdict = classify(text)
        shown = licence or "UNIDENTIFIED"
        if verbose:
            print(f"font   {font.name:<34} {'':<12} {shown}")
        if verdict == "refused":
            failures.append(f"{font.name} — {shown} ({candidates[0].name})")
    return failures


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--list", action="store_true",
                        help="print every package and its verdict")
    args = parser.parse_args()

    graph = deps_graph()
    versions = {p["name"]: p.get("version", "") for p in graph["packages"]}
    ships, dev_only = shipping_closure(graph)

    failures: list[str] = check_bundled_fonts(args.list)
    dev_notes: list[str] = []
    exempted: list[str] = []
    counts: dict[str, int] = {}

    for name in sorted(ships | dev_only):
        licence, verdict = classify(licence_text(name, versions.get(name, "")))
        shown = licence or "UNIDENTIFIED"
        if name in ships:
            counts[shown] = counts.get(shown, 0) + 1
        if args.list:
            scope = "ships " if name in ships else "dev   "
            print(f"{scope} {name:<34} {versions.get(name,''):<12} {shown}")
        if verdict == "refused":
            line = f"{name} {versions.get(name, '')} — {shown}"
            if name in EXEMPT:
                exempted.append(f"{line}\n      {EXEMPT[name]}")
            elif name in ships:
                failures.append(line)
            else:
                dev_notes.append(line)

    # A stale exemption is worse than none: it silently excuses a package that has
    # since changed licence or left the graph. Same rule as the palette test's
    # known-violation set — every entry must still be real.
    stale = sorted(set(EXEMPT) - (ships | dev_only))
    if stale:
        print()
        print("STALE EXEMPTIONS — no longer in the dependency graph, "
              f"remove them from EXEMPT: {', '.join(stale)}")
        return 1

    print()
    fonts = sorted((Path(__file__).resolve().parent.parent / "assets" / "fonts")
                   .glob("*.ttf"))
    print(f"Shipping closure: {len(ships)} packages "
          f"({len(dev_only)} more are build/test only), "
          f"{len(fonts)} bundled fonts.")
    for licence, n in sorted(counts.items(), key=lambda kv: -kv[1]):
        print(f"  {n:>3}  {licence}")

    if exempted:
        print()
        print("Exempt — in the dependency graph, measured absent from the "
              "Android artifact:")
        for line in exempted:
            print(f"  ~ {line}")

    if dev_notes:
        print()
        print("Build/test only — reported, not a failure (not in the APK):")
        for line in dev_notes:
            print(f"  · {line}")

    if failures:
        print()
        print("REFUSED — these ship to handsets:")
        for line in failures:
            print(f"  ✗ {line}")
        print()
        print("Every dependency compiled into this app must be under a "
              "permissive licence: organizations self-host and rebuild it, and "
              "they inherit whatever is in here. An UNIDENTIFIED verdict is a "
              "refusal on purpose — a licence this script cannot read is one a "
              "person should look at. If the licence is genuinely permissive, "
              "add its marker to ALLOWED in this file, in the same commit, with "
              "the package that prompted it named.")
        return 1

    print()
    print("Licence audit clean — everything that ships is permissive.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
