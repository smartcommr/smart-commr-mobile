#!/usr/bin/env bash
# MOB-09 Section H on hardware: does the priority ranking actually reorder
# under a real finger? (BUILD_PLAN 7.3, FR-M-013 step 4.)
#
#   bash tool/durability/needs_ranking.sh
#
# **Why this scenario exists.** The widget test only reorders when the pointer
# is moved in ten discrete steps — a single `tester.drag` does nothing at all.
# That looked like a warning about the app: `PriorityRankingList` nests a
# `ReorderableListView` (with `NeverScrollableScrollPhysics`) inside the
# section's own scrolling `ListView`, so drag-to-reorder and parent-scroll
# compete in the same gesture arena, and if the parent wins the vertical drag
# then reordering — the *only* way to override the suggested ranking, which
# FR-M-013 requires — is impossible on a handset.
#
# **It is not.** Verified 2026-07-29 on the API-35 emulator: one slow
# `input swipe` on the handle reorders first time, writes the override, and Done
# then refuses until a reason is given. The widget test's stepped gesture is a
# `tester.drag` artefact, nothing more. This scenario stays because the check is
# cheap and the failure mode it rules out is severe — a requirement silently
# unreachable on a phone.
#
# **The signal is not the screen.** A reorder is only real if it reached the
# payload, and the payload lives in an encrypted database this script cannot
# read. What it can read is the consequence: the app writes `final_ranking`
# only when the order actually changes, so "Restore the suggested order"
# appearing is proof the write happened, where the row order alone would only
# prove the list animated. The last step goes further and checks the
# *requirement* — that Done refuses an override with no justification.
set -euo pipefail
cd "$(dirname "$0")/../.."
source tool/durability/adb_lib.sh

require_device
disable_soft_keyboard
trap 'restore_soft_keyboard || true' EXIT

# A reveal that may legitimately find nothing.
#
# `ui_reveal` ends in `fail`, which `exit`s — and an exit inside an `if`
# condition still kills the whole script. Worse, the idiom that looks safest
# (`if ui_reveal "x" >/dev/null 2>&1; then`) also swallows the FAIL line, so the
# run just stops after its last log with no error and exit 0. That cost a run
# here. This returns 1 instead, for the several places below where "is this on
# the screen at all?" is a real question and not an assertion.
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

# A scenario that failed mid-form leaves the app on a full-screen capture route
# with no shell to navigate, so start from a known place every time.
force_stop
launch
unlock

# ---------------------------------------------------------------- open MOB-09
ui_tap_text "Needs Assessment" 30
# MOB-09 has EIGHT sections, so the hub scrolls on a phone and Section H is
# below the fold — a dump only shows built widgets, so it has to be revealed
# before it can be found at all.
ui_reveal "Priority ranking" >/dev/null || fail "Section H never came into view"
sleep 1.5

# One answer in one sector, so there is something to rank. Protection's five
# questions are all yes_no; "GBV present?" answered Yes is a deficit, which is
# enough to make the ranking non-empty (a blank assessment deliberately shows
# "No scores yet" instead — see BUILD_PLAN 7 (d)).
log "answering one sector question"
ui_reveal "Protection" >/dev/null || fail "Protection section not on the hub"
sleep 1.5
ui_tap_last "Protection"
ui_reveal "GBV present?" >/dev/null || fail "GBV question never appeared"
sleep 1.5
GBV_Y=$(ui_find --last "GBV present?" | awk '{print $2}')
[ -n "$GBV_Y" ] || fail "could not locate the GBV question"
# The Yes/No pair sits below its label; take the first "Yes" under it.
YES=$(python3 tool/durability/find_node.py --below "$GBV_Y" "Yes" "$DUMP")
[ -n "$YES" ] || fail "no Yes control under the GBV question"
# shellcheck disable=SC2086
_adb shell input tap $YES
sleep 1.5
_adb shell input keyevent KEYCODE_BACK
sleep 2

# --------------------------------------------------------------- confirm first
# The drag list does not exist until a ranking has been confirmed — that is the
# design (the confirmation IS the payload), so getting here is also a check of
# it.
#
# **Re-runnable, which for this tool means resumable.** A second run reopens the
# SAME draft, already confirmed and possibly already overridden by the first, so
# neither "Confirm priorities" nor a pristine ranking can be assumed. The
# alternative — a fresh draft each time — would need the previous one submitted
# or deleted, and would quietly stop testing the resume path, which is the one
# the design leans on.
log "opening Section H"
ui_reveal "Priority ranking" >/dev/null || fail "Section H never came into view"
sleep 1.5
ui_tap_last "Priority ranking"
sleep 1.5

# Clear an override left by an earlier run, so "no override yet" is a real
# precondition rather than a hope.
if try_reveal "Restore the suggested order"; then
  log "clearing the override a previous run left behind"
  ui_tap_last "Restore the suggested order"
  sleep 1.5
fi

if try_reveal "Confirm priorities"; then
  sleep 1.5
  ui_tap_last "Confirm priorities"
  ui_assert_text "Priorities confirmed" 20
  log "confirmed the suggested ranking"
else
  try_reveal "Priorities confirmed" \
    || fail "Section H offers neither a confirm action nor a confirmed ranking"
  log "already confirmed by an earlier run — carrying on"
fi

if ui_dump && [ -n "$(ui_find 'Restore the suggested order')" ]; then
  fail "an override still exists before anything was dragged"
fi
log "no override yet, as expected"

# ------------------------------------------------------------- read the order
# A ranking row arrives as ONE merged node whose label is the rank badge and the
# sector name joined by a newline — `content-desc="1&#10;WASH"` — because Flutter
# merges the row's semantics and `uiautomator` escapes the newline. So the rank
# is read straight out of the label rather than inferred by sorting, and matching
# on a bare sector name finds nothing at all (that name is also what the score
# bar above says, which is the trap this replaced).
read_order() {
  ui_dump || return 1
  python3 "$DURABILITY_DIR/rank_rows.py" "$DUMP"
}

log "order before the drag:"
BEFORE=$(read_order) || fail "could not read the ranking rows"
printf '%s\n' "$BEFORE" | awk -F'\t' '{printf "  %s. %s (y=%s)\n", $1, $2, $3}'

ROWS=$(printf '%s\n' "$BEFORE" | grep -c . || true)
[ "$ROWS" -ge 2 ] || fail "expected at least 2 ranking rows, saw $ROWS"

Y1=$(printf '%s\n' "$BEFORE" | sed -n '1p' | cut -f3)
Y2=$(printf '%s\n' "$BEFORE" | sed -n '2p' | cut -f3)
SECOND=$(printf '%s\n' "$BEFORE" | sed -n '2p' | cut -f2)
RIGHT=$(printf '%s\n' "$BEFORE" | sed -n '2p' | cut -f4)

# The 48 dp handle sits at the row's right edge. Taken from the ROW's own right
# bound rather than from a screen-width guess, so it survives a layout change.
HANDLE_X=$((RIGHT - 48))

# ---------------------------------------------------------------- the gesture
# **One slow `input swipe`, not a loop of `input motionevent`.** The stepped
# version — press, twelve small moves, release, mirroring what the widget test
# has to do — reordered NOTHING on device, and read exactly like the gesture-
# arena failure this scenario was written to catch. It was an artefact of the
# harness: each `adb shell input motionevent` is a separate process, so the
# MOVEs never joined the DOWN's pointer stream and Flutter dropped them. A
# single `input swipe` is one coherent stream and reorders first time.
#
# Worth keeping as a rule: `input motionevent` cannot compose a multi-event
# gesture across adb invocations. If a drag "fails" on device, prove the
# injection works before believing anything about the app — the same trap as
# reading two on-screen numbers and assuming both were live (Phase 5).
#
# Slow on purpose (1.2 s). A quick stroke is a fling, which the parent list
# would take instead.
log "dragging '$SECOND' from y=$Y2 up past y=$Y1 (handle x=$HANDLE_X)"
_adb shell input swipe "$HANDLE_X" "$Y2" "$HANDLE_X" "$((Y1 - 50))" 1200

# ----------------------------------------------------------------- the verdict
#
# **Read until the order stops changing, never once after a fixed sleep.**
# A `sleep 2` here produced a FALSE FAILURE on 2026-08-05: the reorder animation
# and the list's own auto-scroll were both still running, so the single dump
# caught a mid-flight frame in which every row had moved by the same -266 px —
# the same relative order, and therefore "the drag did not reorder". The `fail()`
# handler then printed the screen a moment later showing `1 Health / 2 WASH`, so
# the failure message and the evidence beneath it disagreed. It also contradicted
# Phase 7's finding that the drag works on hardware, which is the more expensive
# kind of wrong: a harness that retracts a real result.
#
# Two consecutive identical reads is the condition, because the sector ORDER is
# what is being asserted and it stabilises before the pixels do — waiting on
# coordinates would wait forever on a list that ends mid-scroll.
log "order after the drag (waiting for it to settle):"
AFTER=""
for _settle in 1 2 3 4 5 6 7 8; do
  sleep 2
  NEXT=$(read_order) || continue
  NEXT_ORDER=$(printf '%s\n' "$NEXT" | cut -f2)
  if [ -n "$AFTER" ] && [ "$NEXT_ORDER" = "$(printf '%s\n' "$AFTER" | cut -f2)" ]; then
    AFTER="$NEXT"
    log "  settled after ${_settle} read(s)"
    break
  fi
  AFTER="$NEXT"
done
[ -n "$AFTER" ] || fail "could not re-read the ranking rows"
printf '%s\n' "$AFTER" | awk -F'\t' '{printf "  %s. %s (y=%s)\n", $1, $2, $3}'

NEW_FIRST=$(printf '%s\n' "$AFTER" | sed -n '1p' | cut -f2)

# The override affordances sit below the five rows, off the bottom of a phone
# screen — so this has to be revealed, not merely dumped. Checking without
# scrolling reported "no override written" on a run where it had been.
OVERRIDE=""
if try_reveal "Restore the suggested order"; then
  OVERRIDE="yes"
fi

echo
if [ -z "$OVERRIDE" ] && [ "$NEW_FIRST" = "$SECOND" ]; then
  fail "the list reordered on screen but NO override was written — the drag
       animated without reaching the payload, which is the worst outcome:
       the worker sees their choice and the server never does"
elif [ -z "$OVERRIDE" ]; then
  fail "the drag did NOT reorder. '$NEW_FIRST' is still first, '$SECOND' did
       not move, and no override was written. If the injection is sound (see
       the gesture note above), the parent ListView is winning the vertical
       drag in the gesture arena, and overriding the suggested ranking is
       impossible on a handset."
fi

[ "$NEW_FIRST" = "$SECOND" ] \
  || fail "an override was written but '$SECOND' is not first — the payload and
       the screen disagree about the order, which is worse than either failing"

log "a real drag reordered the list and wrote the override:"
log "       '$SECOND' is now first, and the restore action appeared."

# ------------------------------------------------- the requirement, not the UI
# FR-M-013 step 4: an override needs a justification BEFORE submit. Done must
# refuse while the box is empty, and say so where the worker can see it.
#
# The message is the signal, not the screen we land on: `override_justification`
# is a text input, and Flutter hands its label to Android as `hintText`, which
# the XML has no column for — so the field itself is invisible in a dump and
# only its blocking message can be read (Phase 5 gotcha (c)).
log "checking Done refuses an override with no reason"
ui_tap_last "Done"
sleep 2
ui_dump || fail "no dump after Done"
if [ -z "$(ui_find 'Say why you changed the order')" ]; then
  if [ -n "$(ui_find 'Priority ranking')" ]; then
    fail "Done was refused but nothing on screen says why — the worker is
         stuck with no way to know what to fix"
  fi
  fail "Done was ACCEPTED with an overridden ranking and no justification —
       FR-M-013 step 4 is not enforced on device"
fi

echo
log "PASS — the drag reorders under a real gesture, the override reaches the"
log "       payload, and Done refuses it until the worker says why."
