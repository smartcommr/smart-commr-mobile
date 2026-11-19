#!/usr/bin/env bash
# Re-vendors the rendering-contract golden corpus from the backend repo.
#
# `test/golden/rendering/` is shared VERBATIM with the CoMM-R backend
# (docs/rendering-contract-v1.md §9) — the same discipline as the needs-
# scoring corpus: one fixture set, two consumers (this renderer and the web
# preview). Run this after the backend deliberately changes the contract,
# then run `flutter test test/core/rendering_conformance_test.dart` and fix
# whatever the harness reports. Never hand-edit the vendored files.
set -euo pipefail

BACKEND="${1:-$HOME/Desktop/projects/personal/smart_comm-r}"
SOURCE="$BACKEND/modules/forms_engine/tests/golden/rendering"
TARGET="$(cd "$(dirname "$0")/.." && pwd)/test/golden/rendering"

if [ ! -d "$SOURCE" ]; then
  echo "Backend corpus not found: $SOURCE" >&2
  echo "Usage: bash tool/sync_rendering_corpus.sh [path-to-backend-repo]" >&2
  exit 1
fi

rm -rf "$TARGET"
mkdir -p "$TARGET"
cp -R "$SOURCE/." "$TARGET/"
COUNT=$(ls -1 "$TARGET/documents"/*.json | wc -l | tr -d ' ')
echo "Vendored $COUNT documents from $SOURCE"
git status --short test/golden/rendering || true
