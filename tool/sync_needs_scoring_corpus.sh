#!/usr/bin/env bash
# Re-vendors the MOB-09 needs-deficit-scoring corpus from the backend repo.
#
# `test/golden/needs_scoring/` is shared VERBATIM with the CoMM-R backend
# (SRD §"MOB-09 Appendix", AC-M-MOB09-A) — the same discipline as the
# rendering and campaign corpora: one fixture set, two implementations. Each
# fixture is an assessment `sections` payload plus the exact scores it must
# produce: per-sector raw score, max possible, normalized deficit, and the
# suggested ranking in order.
#
# The point of the corpus is that the server RE-SCORES every assessment on
# approval and flags any record whose numbers disagree with the device's
# (`materialize_needs_assessment` → `score_mismatch`). A divergence is
# therefore not a cosmetic difference — it marks the worker's record for
# review. Run this after the backend deliberately changes the spec, then run
# `flutter test test/core/needs_scoring_conformance_test.dart` and fix what it
# reports. Never hand-edit the vendored files.
set -euo pipefail

BACKEND="${1:-$HOME/Desktop/projects/personal/smart_comm-r}"
SOURCE="$BACKEND/modules/mobilization/tests/golden/needs_scoring"
TARGET="$(cd "$(dirname "$0")/.." && pwd)/test/golden/needs_scoring"

if [ ! -d "$SOURCE" ]; then
  echo "Backend corpus not found: $SOURCE" >&2
  echo "Usage: bash tool/sync_needs_scoring_corpus.sh [path-to-backend-repo]" >&2
  exit 1
fi

rm -rf "$TARGET"
mkdir -p "$TARGET"
cp -R "$SOURCE/." "$TARGET/"
COUNT=$(ls -1 "$TARGET"/*.json | wc -l | tr -d ' ')
echo "Vendored $COUNT needs-scoring fixtures from $SOURCE"
git status --short test/golden/needs_scoring || true
