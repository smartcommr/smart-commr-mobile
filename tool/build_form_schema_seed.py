#!/usr/bin/env python3
"""
Builds `assets/seed/form_schemas_seed.json` from the backend's published documents.

A first-launch seed for the form schemas, the same shape and discipline as the option
lists beside it: the backend's own artefacts, version-gated, upsert-only, and superseded
by `/sync/schemas` on the first sync.

**Why it exists.** A tool with a `schemaCode` and no schema row falls through to
`PlaceholderToolScreen`, which says "this tool arrives in build phase N" — so a device
that has not pulled schemas tells the worker a built, published tool is unbuilt. Seeding
removes the state; the placeholder fix removes the lie when it is still reached (a tool
published after the app shipped).

**Highest version per code only.** The device keeps older versions when sync delivers
them, because a submission binds permanently to the version it was captured under
(P-QA-5) — but a device that has never synced holds no drafts against an older version,
so seeding one would be weight with no reader.

    python3 tool/build_form_schema_seed.py [path-to-backend-repo]

Run it after the backend publishes or revises a document, then
`flutter test test/core/form_schema_seed_test.dart`. Never hand-edit the output.
"""

from __future__ import annotations

import hashlib
import json
import os
import sys
from pathlib import Path

DEFAULT_BACKEND = Path.home() / "Desktop" / "projects" / "personal" / "smart_comm-r"


def main() -> int:
    backend = Path(sys.argv[1]) if len(sys.argv) > 1 else DEFAULT_BACKEND
    source = backend / "modules" / "forms_engine" / "tests" / "golden" / "rendering" / "documents"
    if not source.is_dir():
        print(f"Backend corpus not found: {source}", file=sys.stderr)
        print("Usage: python3 tool/build_form_schema_seed.py [path-to-backend-repo]", file=sys.stderr)
        return 1

    # Highest version per code.
    latest: dict[str, tuple[int, Path]] = {}
    for path in sorted(source.glob("*.json")):
        code, _, version = path.stem.rpartition(".v")
        n = int(version)
        if code not in latest or n > latest[code][0]:
            latest[code] = (n, path)

    schemas = []
    for code in sorted(latest):
        version, path = latest[code]
        schemas.append({"code": code, "version": version, "document": json.loads(path.read_text(encoding="utf-8"))})

    payload = json.dumps(schemas, ensure_ascii=False, sort_keys=True).encode()
    doc = {
        "_meta": {
            # Content-addressed, so re-running with no change leaves the file — and the
            # devices that already applied it — untouched. `ensureSeeded` no-ops on an
            # unchanged version, so a hand-picked version string that somebody forgets
            # to bump is a seed that never lands (the phase 13.2b lesson).
            "version": "1-" + hashlib.sha256(payload).hexdigest()[:12],
            "generated_by": "tool/build_form_schema_seed.py",
            "note": "Backend documents, verbatim. Superseded by /sync/schemas.",
        },
        "schemas": schemas,
    }

    target = Path(__file__).resolve().parent.parent / "assets" / "seed" / "form_schemas_seed.json"
    target.write_text(json.dumps(doc, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
    size = os.path.getsize(target) / 1024
    print(f"Wrote {target.relative_to(target.parent.parent.parent)} — {len(schemas)} documents, {size:.0f} KB")
    print(f"  version {doc['_meta']['version']}")
    for entry in schemas:
        print(f"  {entry['code']} v{entry['version']}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
