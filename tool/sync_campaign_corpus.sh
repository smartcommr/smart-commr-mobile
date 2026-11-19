#!/usr/bin/env bash
# Re-vendors the campaign-execution cross-check corpus from the backend repo.
#
# `test/golden/campaign_crosschecks/` is shared VERBATIM with the CoMM-R
# backend (sync contract §7.4, M-REP-002) — same discipline as the rendering
# and needs-scoring corpora: one fixture set, two implementations. Each fixture
# is a REP-07/REP-06 payload plus the exact violations it must produce: same
# machine code, same "/"-joined path, same field-worker message, same ORDER.
#
# The device blocks submit on these rules and the server mirrors them at ingest;
# a record the device accepted must never be rejected on arrival for a rule the
# device could have caught. Run this after the backend deliberately changes the
# rules, then run the P10 cross-check conformance test and fix what it reports.
# Never hand-edit the vendored files.
set -euo pipefail

BACKEND="${1:-$HOME/Desktop/projects/personal/smart_comm-r}"
SOURCE="$BACKEND/modules/monitoring/tests/golden/campaign_crosschecks"
TARGET="$(cd "$(dirname "$0")/.." && pwd)/test/golden/campaign_crosschecks"

if [ ! -d "$SOURCE" ]; then
  echo "Backend corpus not found: $SOURCE" >&2
  echo "Usage: bash tool/sync_campaign_corpus.sh [path-to-backend-repo]" >&2
  exit 1
fi

rm -rf "$TARGET"
mkdir -p "$TARGET"
cp -R "$SOURCE/." "$TARGET/"
COUNT=$(ls -1 "$TARGET"/*.json | wc -l | tr -d ' ')
echo "Vendored $COUNT cross-check fixtures from $SOURCE"
git status --short test/golden/campaign_crosschecks || true
