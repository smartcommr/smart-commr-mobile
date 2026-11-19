#!/usr/bin/env bash
# The whole journey, as a field user does it (BUILD_PLAN 12.7, FR-M-001/020).
#
#   bash tool/durability/field_walk.sh
#
# Not a durability scenario and not a unit of a phase DoD: this is the walk you
# do before handing a phone to somebody. Provision, go where there is no signal,
# capture, come back, and check the instance actually has it.
#
# It passed on an Infinix X6837 against docker-dev on 2026-08-05: captured
# offline, queued, reconnected, sent unaided in about twelve seconds, the chip
# read "Sent", and the server held exactly one submission with every field
# intact — including the `settlement` reference whose picker had silently broken
# every other MOB-04 scenario.
#
# The form itself is `capture_mob04` in adb_lib.sh, shared with run.sh, sync.sh
# and soak.sh.
set -euo pipefail
cd "$(dirname "$0")/../.."
source tool/durability/adb_lib.sh

BACKEND="${BACKEND:-$HOME/Desktop/projects/personal/smart_comm-r}"
DEV_EMAIL="${DEV_EMAIL:-worker@test.ng}"
DEV_PASSWORD="${DEV_PASSWORD:-FieldTest123}"
SETTLEMENT="Field walk $(date +%H%M%S)"

require_device
resolve_instance_url
discover_geo
install_app
disable_soft_keyboard
trap 'airplane_off || true; restore_soft_keyboard || true' EXIT

query_backend() {
  local out
  if ! out=$( ( cd "$BACKEND" && docker compose -f docker-compose.dev.yml exec -T web \
        python manage.py shell -c "$1" ) 2>&1 ); then
    fail "the backend query failed — is docker-dev up?
$out"
  fi
  printf '%s\n' "$out" | tr -d '\r'
}

log "STEP 1 — offline, as a worker in a compound"
airplane_on
# force_stop first: `launch` on a live app only resumes it, and a previous run
# that died mid-capture leaves the app on that route, where `unlock` waits for a
# Home that never comes.
force_stop; launch; unlock
ui_assert_text "SMART CoMM-R" 30

log "STEP 2 — mapping a community: $SETTLEMENT"
# "Conflict-prone", not the old free-text "Calm": security situation is a tile
# group now, and a label that is not on the tiles cannot be tapped.
capture_mob04 "$SETTLEMENT" "Conflict-prone"

log "STEP 3 — saved offline and waiting"
# The per-record chip is on Communities; the grid carries only the global badge.
ui_tap_text "Communities"
ui_assert_text "$SETTLEMENT" 30
ui_assert_text "Waiting to send" 20

log "STEP 4 — back in signal; the app should send by itself"
airplane_off
force_stop; launch; unlock

sent=0
for attempt in 1 2 3 4 5 6 7 8; do
  sleep 12
  # The badge lives on the CAPTURE GRID and the chips on Communities, so an
  # expired session and a full queue are two facts on two screens.
  ui_tap_text "Capture" >/dev/null 2>&1 || true
  sleep 1
  if ui_dump && [ -n "$(ui_find 'Sign in again')" ]; then
    log "the session had lapsed — signing in again, as a worker would"
    ui_tap_text "Sign in again to send"
    ui_wait "Sign in again" 20 >/dev/null || fail "the re-auth screen never opened"
    ui_type_into 0 "$DEV_EMAIL"
    ui_type_into 1 "$DEV_PASSWORD"
    ui_hide_keyboard
    # The Button, not the app-bar title "Sign in again" which contains it —
    # ui_find matches substrings (the --exact trap).
    ui_tap_last "Sign in"
    sleep 8
  fi
  ui_tap_text "Communities" >/dev/null 2>&1 || true
  sleep 1
  if ui_dump && [ -z "$(ui_find 'Waiting to send')" ]; then
    sent=1
    log "the queue cleared on its own after $attempt check(s)"
    break
  fi
  log "still sending (check $attempt)"
done

log "STEP 5 — the verdict, read from the instance"
# `workflow.Submission`, NOT `projects.Community`: a Community row is
# materialized later, on approval, so counting Communities asks "has a supervisor
# approved this" and reads "no" as data loss.
RESULT=$(query_backend "
from django.apps import apps
S = apps.get_model('workflow', 'Submission')
hits = []
for r in S.objects.all().order_by('-created_at')[:50]:
    p = getattr(r, 'payload', None)
    nm = (p or {}).get('settlement_name', '') if isinstance(p, dict) else ''
    if nm == '$SETTLEMENT':
        hits.append((r.tool_code, str(r.state), nm))
print('COUNT', len(hits))
for h in hits: print('ROW', h)
")
printf '%s\n' "$RESULT"

COUNT=$(printf '%s\n' "$RESULT" | awk '/^COUNT/ {print $2}')
if [ "$COUNT" != "1" ]; then
  fail "expected exactly ONE submission for '$SETTLEMENT', the instance has $COUNT
$RESULT"
fi
[ "$sent" -eq 1 ] || log "NOTE: the device still showed work waiting, but the server has the record"

log "PASS — captured with no signal, sent itself when signal returned,"
log "       and the instance holds exactly one copy of it"
