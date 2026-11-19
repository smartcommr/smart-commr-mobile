#!/usr/bin/env bash
# The MOB-09 -> MOB-10 chain, captured entirely offline (BUILD_PLAN 7.4,
# FR-M-011 alternate flow: "Source assessment not yet synced").
#
#   bash tool/durability/needs_to_prioritization.sh
#
# **What this exists to prove.** MOB-10 links to the assessment it prioritizes by
# **client_uuid**, not by a server id, so a worker can prioritize an assessment
# they captured an hour ago with no signal since. Nothing about that is visible
# on the handset: the link is only real if the server resolves it on ingest, and
# the only place to check is the server. So the whole capture happens in airplane
# mode and the verdict is read out of Postgres.
#
# It also checks the seeding: MOB-10's steps are pre-populated from the source
# assessment's identified needs, in that assessment's own ranked order
# (M-MOB10-010).
#
# Requires docker-dev reachable and the device provisioned into a project that
# has communities — `provision.sh` selects "Dashboard Demo", which is the only
# seeded project that does (Polio Outreach Kano has none, and every community
# picker would be empty).
set -euo pipefail
cd "$(dirname "$0")/../.."
source tool/durability/adb_lib.sh

BACKEND="${BACKEND:-$HOME/Desktop/projects/personal/smart_comm-r}"
COMMUNITY="${COMMUNITY:-Demo Settlement 1}"
NEED_TEXT="${NEED_TEXT:-The primary school has no roof}"

require_device
disable_soft_keyboard
trap 'restore_soft_keyboard || true; airplane_off || true' EXIT

try_reveal() {
  local needle="$1" i
  if ui_dump && [ -n "$(ui_find "$needle")" ]; then return 0; fi
  for (( i=0; i<6; i++ )); do
    ui_scroll_up
    if ui_dump && [ -n "$(ui_find "$needle")" ]; then return 0; fi
  done
  for (( i=0; i<6; i++ )); do
    ui_scroll_down
    if ui_dump && [ -n "$(ui_find "$needle")" ]; then return 0; fi
  done
  return 1
}

open_section() {
  ui_reveal "$1" >/dev/null || fail "section '$1' is not on the hub"
  sleep 1.5
  ui_tap_last "$1"
  sleep 1.5
}

leave_section() {
  _adb shell input keyevent KEYCODE_BACK
  sleep 2
}

# The first Yes/No pair on the current screen — that section's first field. See
# needs_reconfirm.sh for why a question inside a group cannot be addressed by
# its own label.
answer_first() {
  local answer="$1" coords
  ui_dump || fail "no dump on the section screen"
  coords=$(python3 "$DURABILITY_DIR/find_node.py" --exact --nth 0 "$answer" "$DUMP" || true)
  [ -n "$coords" ] || fail "no '$answer' control on this screen"
  # shellcheck disable=SC2086
  _adb shell input tap $coords
  sleep 1.5
}

# Opens a `reference` picker and chooses an option.
#
# `ui_pick_option` cannot be used here: it taps the FIRST node matching the field
# name, and on this screen that is the app-bar title — "Community &
# demographics" contains "Community", so the tap lands on static text, the search
# text goes nowhere, and the failure reads as "the option never appeared" when the
# sheet never opened. The picker button is always the later match.
pick_reference() {
  local field="$1" option="$2"
  ui_reveal "$field" >/dev/null || fail "no '$field' picker on this screen"
  sleep 1.5
  ui_tap_last "$field"
  # The sheet's search box is its only text input; then the LAST match, because
  # once the box contains "Demo" the box itself matches the needle first.
  ui_type_into 0 "$option"
  ui_tap_last "$option" 15
}

# Answers one segmented/tile choice by its own label — these are separate nodes,
# unlike the questions above them.
pick_choice() {
  local option="$1" coords
  ui_dump || fail "no dump on the step screen"
  coords=$(python3 "$DURABILITY_DIR/find_node.py" --exact "$option" "$DUMP" || true)
  if [ -z "$coords" ]; then
    ui_reveal "$option" >/dev/null || fail "no '$option' control on this screen"
    coords=$(python3 "$DURABILITY_DIR/find_node.py" --exact "$option" "$DUMP" || true)
  fi
  [ -n "$coords" ] || fail "no '$option' control on this screen"
  # shellcheck disable=SC2086
  _adb shell input tap $coords
  sleep 1.5
}

query_backend() {
  ( cd "$BACKEND" && docker compose -f docker-compose.dev.yml exec -T web \
      python manage.py shell -c "$1" ) 2>/dev/null | tr -d '\r'
}

# ------------------------------------------------------------------- offline
log "going offline for the whole capture"
airplane_on
force_stop
launch
unlock

# --------------------------------------------------------------- MOB-09 first
log "MOB-09: community, one sector gap, one identified need, confirm, send"
ui_tap_text "Needs Assessment" 30
sleep 1.5

open_section "Community & demographics"
pick_reference "Community" "$COMMUNITY"
leave_section

open_section "Education"
answer_first "No"                       # schools_available — a weight-3 gap
leave_section

# The identified-needs text is what MOB-10 seeds its steps from, so without it
# the chain has nothing to prioritize. Boxes are addressed by ordinal because the
# group merges their labels; document order is health, wash, education,
# livelihood, protection, so #2 is Education — the sector just given a gap.
open_section "Identified needs"
ui_dump || fail "no dump on the Identified needs screen"
BOX=$(python3 "$DURABILITY_DIR/find_node.py" --nth-class EditText 2 "$DUMP" || true)
[ -n "$BOX" ] || fail "no third text box in Identified needs"
# shellcheck disable=SC2086
_adb shell input tap $BOX
sleep 1
# Cleared first: `input text` inserts at the cursor, so a re-run would otherwise
# append and the server assertion would hunt for text that never existed.
_adb shell input keyevent KEYCODE_MOVE_END
for _ in $(seq 1 60); do _adb shell input keyevent KEYCODE_DEL; done
_adb shell input text "${NEED_TEXT// /%s}"
sleep 1
leave_section

open_section "Priority ranking"
if try_reveal "Restore the suggested order"; then
  ui_tap_last "Restore the suggested order"
  sleep 1.5
fi
if try_reveal "Confirm priorities"; then
  sleep 1.5
  ui_tap_last "Confirm priorities"
fi
try_reveal "Priorities confirmed" || fail "could not get Section H confirmed"
leave_section

ui_reveal "Send" >/dev/null || fail "no Send on the hub"
sleep 1.5
ui_tap_last "Send"
sleep 3
# `ui_find` matches case-insensitively, so "Send" is still "on screen" inside
# "Waiting to send" after a good submit — detect success by ARRIVING somewhere,
# not by a button disappearing (Phase 6 lesson).
ui_wait "Needs Assessment" 20 >/dev/null \
  || fail "MOB-09 did not submit — still on the capture screen"
log "MOB-09 queued (offline)"

# -------------------------------------------------------------- MOB-10 second
log "MOB-10: link the unsynced assessment, prioritize its needs"
# The tile reads "Prioritize Needs" (l10n `toolPrioritization`), not the
# workbook code.
ui_tap_text "Prioritize Needs" 30
sleep 2

# The picker offers "<community> · <ISO date>", built from the local submission —
# there is no server id to offer, which is the whole point.
ui_reveal "Needs assessment" >/dev/null || fail "no assessment picker on step 0"
sleep 1.5
ui_tap_last "Needs assessment"
sleep 2
ui_dump || fail "no dump on the assessment picker"
# The NEWEST assessment, which is the one just captured: the picker orders by
# device seq descending, so newest is the FIRST option. `--last` would take the
# oldest — and once this scenario has run twice there are several assessments for
# the same community, so `--last` silently linked the PREVIOUS run's assessment
# and the SAME_UUID assertion caught it. Anchored below the sheet's search box so
# the box itself (which also matches, once typed into) cannot be selected.
SEARCH_Y=$(python3 "$DURABILITY_DIR/find_node.py" --nth-class EditText 0 "$DUMP" | awk '{print $2}' || true)
PICK=$(python3 "$DURABILITY_DIR/find_node.py" --below "${SEARCH_Y:-0}" "$COMMUNITY" "$DUMP" || true)
[ -n "$PICK" ] || fail "the assessment captured moments ago is NOT in the picker
       — an unsynced source cannot be linked, so FR-M-011's offline path is
       broken"
# shellcheck disable=SC2086
_adb shell input tap $PICK
sleep 2
log "picked the unsynced assessment"

pick_reference "Community" "$COMMUNITY"

ui_reveal "Next" >/dev/null || fail "no Next on step 0"
sleep 1.5
ui_tap_last "Next"
sleep 2

# The seeded need becomes this step's title and its `need` answer.
ui_wait "$NEED_TEXT" 15 >/dev/null \
  || fail "the assessment's identified need did NOT seed a step — MOB-10 has
       nothing pre-populated, so M-MOB10-010's premise is broken"
log "the identified need seeded a step of its own"

log "answering the three controls"
pick_choice "High"
pick_choice "Yes"
pick_choice "Available"

ui_reveal "Next" >/dev/null || fail "no Next on the need step"
sleep 1.5
ui_tap_last "Next"
sleep 2

# The set-review step carries the ranked result.
ui_reveal "Priority order" >/dev/null \
  || fail "no ranked result after the last need"
sleep 1.5
ui_dump || fail "no dump on the result step"
[ -n "$(ui_find 'Score 5')" ] \
  || fail "the ranked result does not show the expected score — high impact +
       actionable + resources available is 3+1+1 = 5"
log "ranked result shows Score 5, as the shared rule requires"

ui_reveal "Next" >/dev/null || fail "no Next on the result step"
sleep 1.5
ui_tap_last "Next"
sleep 2

ui_reveal "Send" >/dev/null || fail "no Send on the review step"
sleep 1.5
ui_tap_last "Send"
sleep 3
log "MOB-10 queued (offline)"

# ---------------------------------------------------------------- reconnect
log "reconnecting and syncing"
airplane_off
sleep 5
ui_tap_any "My Work" "Ayyukana"
sleep 2
# Pull-to-sync, then give the engine room. Submit already fired a sync trigger;
# this is belt and braces for a run where the radio came back slowly.
_ui_swipe 30 70
sleep 20

# ------------------------------------------------------ the verdict: the server
log "reading the verdict from the server, not the screen"
RESULT=$(query_backend "
from workflow.models import Submission
from workflow.services import WorkflowService
from mobilization.models import NeedsAssessment, NeedPrioritization
from django.contrib.auth import get_user_model

a = Submission.objects.filter(tool_code='mob09_needs').order_by('-created_at').first()
p = Submission.objects.filter(tool_code='mob10_prioritization').order_by('-created_at').first()
if not a or not p:
    print('MISSING', 'assessment' if not a else '', 'prioritization' if not p else '')
else:
    print('ARRIVED', a.client_uuid, p.client_uuid)
    print('LINK_RAW', (p.payload or {}).get('assessment'))
    print('SAME_UUID', str((p.payload or {}).get('assessment')) == str(a.client_uuid))
    reviewer = get_user_model().objects.filter(is_superuser=True).first()
    for s in (a, p):
        if s.state != 'approved':
            WorkflowService.review(reviewer, s.id, 'approve')
    na = NeedsAssessment.objects.filter(source_submission_id=a.id).first()
    np_ = NeedPrioritization.objects.filter(source_submission_id=p.id).first()
    print('ASSESSMENT_MATERIALIZED', bool(na))
    if na:
        print('SCORE_MISMATCH', na.score_mismatch)
        print('DEVICE_NORMALIZED', na.device_normalized)
        print('SERVER_NORMALIZED', na.normalized)
        print('SUGGESTED', na.suggested_ranking)
    print('PRIORITIZATION_MATERIALIZED', bool(np_))
    if np_:
        print('RESOLVED_ASSESSMENT', str(np_.assessment_id))
        print('EXPECTED_ASSESSMENT', str(na.id) if na else None)
        print('LINK_RESOLVED', bool(na) and str(np_.assessment_id) == str(na.id))
        print('RANKED', np_.items)
")
printf '%s\n' "$RESULT"

echo
grep -q '^ARRIVED' <<<"$RESULT" || fail "one or both captures never reached the server"
grep -q '^SAME_UUID True' <<<"$RESULT" \
  || fail "the prioritization's payload does not carry the assessment's
       client_uuid — the offline link was never written"
grep -q '^LINK_RESOLVED True' <<<"$RESULT" \
  || fail "the server did NOT resolve the reference to the assessment it
       materialized — the prioritization is stored detached from its source, so
       the sector tie-break reads 0.0 for every need and the web views cannot
       join them.

       This was D4 (docs/BACKEND_SCORING_FIXES.md), fixed backend-side
       2026-07-30: \`materialize_prioritization\` used to match only
       NeedsAssessment.id, which no device can know. If this fails again, either
       the backend regressed or this instance predates the fix — check that
       \`_resolve_assessment_ref\` is present in mobilization/services.py."
grep -q '^SCORE_MISMATCH False' <<<"$RESULT" \
  || log "NOTE: score_mismatch is True. Expected while the backend's
       school_status defect (D2 in docs/BACKEND_SCORING_FIXES.md) is open IF
       that question was answered — it is not answered by this scenario, so a
       True here means something else and is worth chasing."

echo
log "PASS — an assessment captured with no network was linked by client_uuid,"
log "       both records reached the server, and the server resolved the link"
log "       to the assessment it materialized."
