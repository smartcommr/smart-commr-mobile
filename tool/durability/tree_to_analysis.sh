#!/usr/bin/env bash
# The MOB-11 -> MOB-12 chain, captured entirely offline (BUILD_PLAN 8.1/8.2,
# FR-M-014: "MOB-12 rows reference tree causes by text, not FK").
#
#   bash tool/durability/tree_to_analysis.sh
#
# **What this exists to prove.** The workbook's chain is one facilitation
# session: a community group draws its problem tree, and the same worker then
# writes problem rows against it. Nothing about that is online. So the causes
# MOB-12 offers have to come from the device's own MOB-11 capture — the server
# only ever sees a tree after approval, and there is no signal under the tree
# anyway.
#
# Three things a widget test cannot settle, and this can:
#
#   1. A repeatable INSIDE a repeatable works on a handset. MOB-11 is the first
#      published document with one (a cause and its sub-causes), and a nested
#      add-card screen is exactly where a shell-driven form goes wrong.
#   2. The causes reach MOB-12 as chips while the tree is still unsent, and a
#      tap writes them into the row.
#   3. Both records reach the server with their community, and materialize.
#      Until this phase's backend fix both documents published `community` as
#      optional, so a tree captured without one was accepted, approved, and
#      dropped with nothing but a log line.
#
# The verdict is read out of Postgres, never off the screen.
#
# Requires docker-dev reachable and the device provisioned into a project that
# has communities — `provision.sh` with DUR_PROJECT="Dashboard Demo".
set -euo pipefail
cd "$(dirname "$0")/../.."
source tool/durability/adb_lib.sh

BACKEND="${BACKEND:-$HOME/Desktop/projects/personal/smart_comm-r}"
COMMUNITY="${COMMUNITY:-Demo Settlement 1}"
CORE_PROBLEM="${CORE_PROBLEM:-Children are missing routine immunization}"
CAUSE="${CAUSE:-Parents distrust the vaccine team}"
SUB_CAUSE="${SUB_CAUSE:-Rumours after the last round}"
EFFECT="${EFFECT:-Outbreaks spread through the settlement}"
PROBLEM_ROW="${PROBLEM_ROW:-Nobody attends the ward sensitization meeting}"

require_device
disable_soft_keyboard
trap 'restore_soft_keyboard || true; airplane_off || true' EXIT

# Same shape as needs_to_prioritization.sh's: `ui_reveal` ends in `fail`, which
# exits — and an exit inside an `if` condition kills the whole script silently
# when stderr is redirected. This returns 1 instead.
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

# Opens a `reference` picker and chooses an option. `ui_pick_option` taps the
# FIRST match of the field name, which on a capture screen is the app-bar title;
# the picker button is the later match.
pick_reference() {
  local field="$1" option="$2"
  ui_reveal "$field" >/dev/null || fail "no '$field' picker on this screen"
  sleep 1.5
  ui_tap_last "$field"
  ui_type_into 0 "$option"
  ui_tap_last "$option" 15
}

# Types into the Nth text box on the current screen.
#
# Text inputs are NAMELESS in a uiautomator dump — Flutter hands a field's label
# to Android as `hintText`, and the XML has no column for hints — so they are
# addressed positionally, from a known end of the form, never by label.
type_box() {
  local nth="$1" text="$2" coords
  ui_dump || fail "no dump while typing"
  coords=$(python3 "$DURABILITY_DIR/find_node.py" --nth-class EditText "$nth" "$DUMP" || true)
  [ -n "$coords" ] || fail "no text box #$nth on this screen"
  # shellcheck disable=SC2086
  _adb shell input tap $coords
  sleep 1
  _adb shell input keyevent KEYCODE_MOVE_END
  for _ in $(seq 1 80); do _adb shell input keyevent KEYCODE_DEL; done
  _adb shell input text "${text// /%s}"
  sleep 1
  # No keyboard to dismiss: `disable_soft_keyboard` took the IME out of the run
  # entirely, and `input text` injects below that layer.
}

tap_now() {
  local needle="$1"
  ui_reveal "$needle" >/dev/null || fail "no '$needle' on this screen"
  sleep 1.5
  ui_tap_last "$needle"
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

# ------------------------------------------------------------- MOB-11 first
log "MOB-11: community, core problem, a cause with a sub-cause, an effect"
# Revealed, not just tapped: the capture grid scrolls, and by Phase 8 the
# Mobilization group is eight tiles long — MOB-12's is below the fold on a
# 5-inch screen.
tap_now "Problem Tree"
sleep 2

pick_reference "Community" "$COMMUNITY"

# Core problem is the only text box on the form itself; the repeatables open
# screens of their own.
type_box 0 "$CORE_PROBLEM"

tap_now "Add Root cause"
type_box 0 "$CAUSE"
# The nested add-card list — the one sub-level M-MOB11-010 allows, and the first
# repeatable-inside-a-repeatable in the corpus.
tap_now "Add Deeper cause"
type_box 0 "$SUB_CAUSE"
tap_now "Done"
tap_now "Done"

# --- kill and resume, mid-capture (the invariant checklist's own line) -------
# A nested repeatable is the most elaborate thing this app stores in a draft, so
# it is the one worth killing. Force-stop is the OEM task-killer case, not a
# polite exit: nothing gets a chance to flush, and the tree has to be there
# because every write already landed in the encrypted row (M-SYS-021).
log "force-stopping mid-capture"
force_stop
launch
unlock
tap_now "Problem Tree"
sleep 2
tap_now "See the problem tree"
ui_dump || fail "no dump on the tree screen after the kill"
[ -n "$(ui_find "$CAUSE")" ] || fail "the cause did not survive a force-stop"
[ -n "$(ui_find "$SUB_CAUSE")" ] \
  || fail "the SUB-cause did not survive a force-stop — the second level is
       lost on resume, which no widget test would show"
log "both levels survived the kill"
_adb shell input keyevent KEYCODE_BACK
sleep 2

tap_now "Add Effect"
type_box 0 "$EFFECT"
tap_now "Done"

# The picture, on its own screen so it is built from the draft as stored.
tap_now "See the problem tree"
ui_dump || fail "no dump on the tree screen"
[ -n "$(ui_find "$CORE_PROBLEM")" ] || fail "the trunk does not carry the core problem"
[ -n "$(ui_find "$SUB_CAUSE")" ] \
  || fail "the sub-cause is missing from the tree — the second level did not
       survive the nested add-card screen"
log "the tree draws both levels"
_adb shell input keyevent KEYCODE_BACK
sleep 2

tap_now "Send"
sleep 3
ui_wait "Problem Tree" 20 >/dev/null \
  || fail "MOB-11 did not submit — still on the capture screen"
log "MOB-11 queued (offline)"

# ------------------------------------------------------------ MOB-12 second
log "MOB-12: a problem row taking its root causes from the unsent tree"
tap_now "Problem Analysis"
sleep 2

pick_reference "Community" "$COMMUNITY"

tap_now "Add Problems"
type_box 1 "$PROBLEM_ROW"   # 0 is stakeholder_name, 1 is reported_problem

# The chips. This is the assertion the whole scenario is built around: the tree
# is still sitting in the outbox, so anything offered here came off this device.
try_reveal "$CAUSE" \
  || fail "the tree's cause is NOT offered on the row — an unsent MOB-11 capture
       cannot feed MOB-12, so FR-M-014's offline path is broken"
# Settle after every reveal before tapping. A scroll started by a reveal is
# still gliding when the dump is taken, so the coordinates describe where the
# chip WAS (Phase 6 lesson) — and taking a chip reflows the strip, which moves
# the remaining ones. Without this the second tap lands on nothing and the row
# silently keeps one cause.
sleep 1.5
ui_tap_last "$CAUSE"
sleep 2
try_reveal "$SUB_CAUSE" || fail "the sub-cause is not offered as a chip"
sleep 1.5
ui_tap_last "$SUB_CAUSE"
sleep 2
log "took two causes from the tree"

tap_now "Done"
tap_now "Send"
sleep 3
ui_wait "Problem Analysis" 20 >/dev/null \
  || fail "MOB-12 did not submit — still on the capture screen"
log "MOB-12 queued (offline)"

# ---------------------------------------------------------------- reconnect
log "reconnecting and syncing"
airplane_off
sleep 5
ui_tap_any "My Work" "Ayyukana"
sleep 2
_ui_swipe 30 70
sleep 20

# ----------------------------------------------------- the verdict: the server
log "reading the verdict from the server, not the screen"
RESULT=$(query_backend "
from workflow.models import Submission
from workflow.services import WorkflowService
from mobilization.models import ProblemTree, ProblemAnalysisEntry
from django.contrib.auth import get_user_model

t = Submission.objects.filter(tool_code='mob11_problem_tree').order_by('-created_at').first()
a = Submission.objects.filter(tool_code='mob12_problem_analysis').order_by('-created_at').first()
if not t or not a:
    print('MISSING', 'tree' if not t else '', 'analysis' if not a else '')
else:
    print('ARRIVED', t.client_uuid, a.client_uuid)
    print('TREE_COMMUNITY', bool(t.community_id or (t.payload or {}).get('community')))
    print('ANALYSIS_COMMUNITY', bool(a.community_id or (a.payload or {}).get('community')))
    reviewer = get_user_model().objects.filter(is_superuser=True).first()
    for s in (t, a):
        if s.state != 'approved':
            WorkflowService.review(reviewer, s.id, 'approve')
    tree = ProblemTree.objects.filter(source_submission_id=t.id).first()
    entry = ProblemAnalysisEntry.objects.filter(source_submission_id=a.id).first()
    print('TREE_MATERIALIZED', tree is not None)
    print('ANALYSIS_MATERIALIZED', entry is not None)
    if tree:
        print('CORE', tree.core_problem)
        first = (tree.causes or [{}])[0]
        print('CAUSE', first.get('text'))
        print('SUB_CAUSE', [c.get('text') for c in (first.get('children') or [])])
    if entry:
        print('ROW_CAUSES', ((entry.rows or [{}])[0]).get('root_causes'))
")
printf '%s\n' "$RESULT"

printf '%s' "$RESULT" | grep -q '^ARRIVED ' \
  || fail "neither record reached the server"
printf '%s' "$RESULT" | grep -q '^TREE_MATERIALIZED True$' \
  || fail "the approved tree did not become a ProblemTree — the community-less
       silent drop this phase's backend fix exists to prevent"
printf '%s' "$RESULT" | grep -q '^ANALYSIS_MATERIALIZED True$' \
  || fail "the approved analysis did not become a ProblemAnalysisEntry"
printf '%s' "$RESULT" | grep -q "^SUB_CAUSE \['$SUB_CAUSE'\]$" \
  || fail "the sub-cause did not survive the round trip — the second level is
       lost somewhere between the nested card and the server's normalizer"
printf '%s' "$RESULT" | grep -q "^ROW_CAUSES .*$CAUSE" \
  || fail "the row's root_causes does not carry the tree's cause text"
printf '%s' "$RESULT" | grep -q "^ROW_CAUSES .*$SUB_CAUSE" \
  || fail "the row kept only one cause — taking a second chip overwrote the first"

log "PASS — an offline problem tree keeps both levels to the server, and an"
log "       analysis captured against it while unsent carries its cause text"
