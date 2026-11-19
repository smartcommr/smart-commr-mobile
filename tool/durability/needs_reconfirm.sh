#!/usr/bin/env bash
# MOB-09's re-confirm flow across a process kill (BUILD_PLAN 7.3, FR-M-013
# alternate flow: "A-G edited after H computed").
#
#   bash tool/durability/needs_reconfirm.sh
#
# **Why a kill is the whole point.** Section H's design has no "confirmed" flag:
# the stored `suggested_ranking` *is* the confirmation, and the section counts as
# unfinished whenever it differs from what the answers now imply. The claim that
# buys — re-confirmation survives a battery death, where a transient flag would
# not — is the one thing a widget test cannot check, because it rests on the fact
# living in the encrypted draft row rather than in memory. So the sequence never
# revisits Section H before the kill: confirm, leave, change a sector answer,
# force-stop, relaunch.
#
# It also checks the quieter half: an edit that does NOT change the suggested
# order must leave the confirmation alone. A screen that cried "scores changed"
# on every visit would train workers to tap straight through it.
#
# **How questions are addressed, and why it is by position.** Inside a contract
# `group` — every A-G section here — Flutter merges the whole cluster into ONE
# semantics node whose label is all of its questions joined together, so an
# individual question is not addressable in a dump at all (searching "GBV
# present?" returns the node for the entire section). What *is* addressable is
# each option control, which carries its own label. So a question is reached by
# the ordinal of its control among the section's controls, taken from the
# published document's field order — and every tap below is the **first** Yes/No
# pair on its screen, which is that section's first field. Named per sector so a
# document reorder breaks this loudly rather than silently answering the wrong
# question:
#
#   Education first field = schools_available  (availability, weight 3)
#   Health    first field = hf_available       (availability, weight 3)
set -euo pipefail
cd "$(dirname "$0")/../.."
source tool/durability/adb_lib.sh

require_device
disable_soft_keyboard
trap 'restore_soft_keyboard || true' EXIT

# See needs_ranking.sh — `ui_reveal` exits on failure, and an exit inside an `if`
# kills the script silently when stderr is redirected.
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

open_tool() {
  ui_tap_text "Needs Assessment" 30
  sleep 1.5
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

# Answers the FIRST Yes/No pair on the current screen — that section's first
# field. `--exact` matters: "No" is a substring of "Non-functional" and of any
# sentence starting with "No", and a Yes/No pair is the one place where being one
# control out is invisible.
answer_first() {
  local answer="$1" coords
  ui_dump || fail "no dump on the section screen"
  # `|| true` is load-bearing: find_node exits 1 when it matches nothing, and
  # under `set -e` a failing command substitution on an assignment line kills the
  # script *before* the check below can report anything. `ui_find` wraps every
  # call for the same reason.
  coords=$(python3 "$DURABILITY_DIR/find_node.py" --exact --nth 0 "$answer" "$DUMP" || true)
  [ -n "$coords" ] || fail "no '$answer' control on this screen"
  # shellcheck disable=SC2086
  _adb shell input tap $coords
  sleep 1.5
}

top_sector() {
  ui_dump || return 1
  python3 "$DURABILITY_DIR/rank_rows.py" "$DUMP" | sed -n '1p' | cut -f2
}

confirm_if_offered() {
  if try_reveal "Restore the suggested order"; then
    log "clearing an override a previous run left behind"
    ui_tap_last "Restore the suggested order"
    sleep 1.5
  fi
  if try_reveal "Confirm priorities"; then
    sleep 1.5
    ui_tap_last "Confirm priorities"
    ui_assert_text "Priorities confirmed" 20
  else
    try_reveal "Priorities confirmed" \
      || fail "Section H offers neither a confirm action nor a confirmed ranking"
  fi
}

force_stop
launch
unlock
open_tool

# ------------------------------------------------------- a known starting point
log "Education: schools available = No (a weight-3 gap)"
open_section "Education"
answer_first "No"
leave_section

open_section "Priority ranking"
confirm_if_offered
BEFORE=$(top_sector) || fail "could not read the ranking"
log "confirmed; worst sector is '$BEFORE'"
leave_section

# --------------------------------------- an edit that CANNOT change the scores
# Identified-needs text is not a scored indicator at all, so this is inert by
# construction — unlike toggling a sector answer, whose effect depends on what
# the draft already held. The boxes are addressed by ordinal because the group
# merges their labels (see the header); document order is health, wash,
# education, livelihood, protection, so #2 is Education. It also seeds what
# MOB-10 will later prioritize.
log "writing an identified need — cannot affect any score"
open_section "Identified needs"
# A fresh dump: `open_section` last dumped *before* its tap, so `$DUMP` still
# holds the hub at this point and would report no text boxes at all.
ui_dump || fail "no dump on the Identified needs screen"
NEED_BOX=$(python3 "$DURABILITY_DIR/find_node.py" --nth-class EditText 2 "$DUMP" || true)
[ -n "$NEED_BOX" ] || fail "no third text box in Identified needs"
# shellcheck disable=SC2086
_adb shell input tap $NEED_BOX
sleep 1
_adb shell input text "The primary school has no roof"
sleep 1
# No `ui_hide_keyboard` call: no such helper exists, and none is needed —
# `disable_soft_keyboard` at the top of the run means the IME never appears, so
# there is nothing covering the controls and no glide-typing hazard.
leave_section

open_section "Priority ranking"
if try_reveal "The scores have changed"; then
  fail "an edit that touched no scored indicator asked for re-confirmation — a
       screen that cries wolf on every visit trains workers to tap through it"
fi
try_reveal "Priorities confirmed" \
  || fail "the confirmation was lost by an edit that changed no score"
log "confirmation stood, as it should"
leave_section

# ------------------------------------- an edit that DOES change the worst sector
# hf_available = No is a weight-3 Health gap, and it also drops hf_functional
# out of Health's ceiling (10 -> 8), so Health reaches 3/8 — level with
# Education and ahead of it on the canonical tie-break.
log "Health: facility available = No (changes the worst sector)"
open_section "Health"
answer_first "No"
leave_section

# ------------------------------------------------------------------- the kill
# Deliberately WITHOUT reopening Section H first: the point is that nothing had
# to re-render for the fact to be recorded.
log "force-stopping before Section H is ever reopened"
force_stop
sleep 2
launch
unlock
open_tool
open_section "Priority ranking"

if ! try_reveal "The scores have changed"; then
  fail "after a kill Section H does NOT ask for re-confirmation. The stored
       suggestion and the answers disagree and the screen is not saying so, so
       the design's claim that the confirmation lives in the draft row rather
       than in memory is false — and a worker could submit a ranking their own
       answers no longer support."
fi
log "after the kill: 'The scores have changed' — the fact was on disk"

if try_reveal "Priorities confirmed"; then
  fail "Section H claims both 'scores changed' and 'confirmed' at once"
fi

STALE=$(top_sector) || fail "could not read the ranking"
log "still showing the ranking as stored: worst sector '$STALE'"

try_reveal "Confirm priorities" || fail "no way to re-confirm the new scores"
sleep 1.5
ui_tap_last "Confirm priorities"
ui_assert_text "Priorities confirmed" 20
AFTER=$(top_sector) || fail "could not read the ranking after re-confirming"

[ "$AFTER" != "$BEFORE" ] \
  || fail "re-confirming left the worst sector at '$AFTER', so the edit never
       reached the score and the prompt was noise"

echo
log "PASS — an A-G edit that changes the suggested order survives a process kill"
log "       as a re-confirmation prompt; one that changes no score stays quiet;"
log "       and re-confirming moves the worst sector '$BEFORE' -> '$AFTER'."
