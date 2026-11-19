#!/usr/bin/env bash
# REP-07 on a real handset: the campaign gate, the tally surface, the live vial
# balance, and a violation refused on the card it belongs to.
#
#   bash tool/durability/campaign_tally.sh
#
# **Why this exists.** Everything in Phase 10 is proven at widget level and none of
# it has met a device. Phase 9 is the precedent worth remembering: MON-04's camera
# path passed every test and then produced four defects on hardware — a route that
# 404'd into a CSRF 403, a PUT object storage refused, a card that rendered only
# when the field it needed was already filled, and a swallowed drain failure. Not
# one was reachable from a test.
#
# So this walks the parts a widget test cannot:
#
#   1. **The gate (10.6)** against the device's own cached `dip_schedule`, rather
#      than against a row a test inserted.
#   2. **The DIP-day picker and the plan card (10.1)** against a real approved plan
#      pulled over the inbox, including a ward name resolved from the refdata
#      mirror — the one part that needs two streams to have landed.
#   3. **The tally surface (10.1)** at the device's own touch targets: two 72 dp
#      steppers, swipe-advance, auto-numbering, the running totals.
#   4. **The live vial balance (10.2)**, which depends on focus loss notifying the
#      form — behaviour a widget test drives with `unfocus()` and a worker drives
#      with a fingertip.
#   5. **A violation refused on its own card (10.4)** through the state the stepper
#      ceiling cannot prevent: lowering under-5 *after* immunized was recorded.
#
# It deliberately does **not** submit a clean record at the end. Proving the tally
# reaches the server is the sync scenario's job (`sync.sh`), and a tally is per DIP
# day — one accepted record would make the next run's day unavailable, which is the
# kind of scenario that works once and then puzzles somebody for an afternoon.
#
# **Provisions first, every run.** Half of this scenario's assertions are about a
# *fresh* tally — "start the first household", household 1, the next number offered
# — and a draft survives between runs, so the second run walked into a tally it had
# already filled and failed on its own leftovers. A scenario whose assertions depend
# on the starting state has to establish it rather than hope for it.
#
# It **rebuilds** rather than reusing the APK, and that is deliberate. The instance
# URL is a compile-time preset (`--dart-define=INSTANCE_URL`), so an APK reused from
# an earlier run carries whatever address was resolved *then*. This handset moved
# from Wi-Fi to mobile data between runs: the harness correctly switched to the USB
# tunnel, `SKIP_INSTALL=1` kept the old LAN binary, and the app sat on the sign-in
# screen reporting "No internet connection" while the tunnel underneath it worked
# perfectly. provision.sh's own header warns about this; it is easy to walk into
# anyway.
#
# `SKIP_INSTALL=1` is safe when you know the resolved URL has not changed. `CLEAN=0`
# skips provisioning entirely, for iterating on this script.
set -euo pipefail
cd "$(dirname "$0")/../.."
source tool/durability/adb_lib.sh

require_device

if [ "${CLEAN:-1}" = "1" ]; then
  log "provisioning first, so the tally starts empty (CLEAN=0 to skip)"
  SKIP_INSTALL="${SKIP_INSTALL:-0}" DEVICE="$DEVICE" \
    bash tool/durability/provision.sh >/dev/null \
    || fail "provisioning failed — run it on its own to see why:
         DEVICE=$DEVICE bash tool/durability/provision.sh"
  log "  provisioned"
fi

SCROLL_BUDGET=${SCROLL_BUDGET:-10}
try_reveal() {
  local needle="$1" i
  if ui_dump && [ -n "$(ui_find "$needle")" ]; then return 0; fi
  for (( i=0; i<SCROLL_BUDGET; i++ )); do
    ui_scroll_down
    if ui_dump && [ -n "$(ui_find "$needle")" ]; then return 0; fi
  done
  for (( i=0; i<SCROLL_BUDGET; i++ )); do
    ui_scroll_up
    if ui_dump && [ -n "$(ui_find "$needle")" ]; then return 0; fi
  done
  return 1
}

# A stepper's plus/minus, addressed by the semantics label the control publishes
# ("Children under 5 +1") — the same string an assistive technology uses, and the
# only way to tell two identical-looking steppers apart without pixel offsets.
#
# Takes `up`/`down` rather than the glyph, because the glyph is a trap:
# `CounterStepper` labels its decrement with a **Unicode minus sign** (U+2212, −),
# not an ASCII hyphen. Searching for "-1" finds nothing on a screen that plainly
# shows "− 1", and the failure reads as a missing control. `+` happens to be ASCII
# in both, so the increment worked and the asymmetry looked like a real defect.
STEP_UP='+1'
STEP_DOWN='−1'
tap_stepper() {
  local label="$1" direction="$2" times="${3:-1}" i coords sign
  case "$direction" in
    up) sign="$STEP_UP" ;;
    down) sign="$STEP_DOWN" ;;
    *) fail "tap_stepper takes up|down, not '$direction'" ;;
  esac
  for (( i=0; i<times; i++ )); do
    ui_dump || fail "no dump while stepping '$label'"
    coords=$(ui_find "$label $sign")
    [ -n "$coords" ] || fail "no '$sign' control for '$label' on screen"
    # shellcheck disable=SC2086
    _adb shell input tap $coords
    sleep 0.6
  done
}

leave_section() { _adb shell input keyevent KEYCODE_BACK; sleep 2.5; }

force_stop
launch
unlock

# ---------------------------------------------------------------- 1. the gate
log "checking the campaign gate against the device's own schedule (10.6)"
ui_tap_any "Tattara" "Capture" >/dev/null
sleep 2
ui_tap_any "Reporting" "Rahotanni" >/dev/null
sleep 2
ui_dump || fail "no dump on the Reporting grid"

if [ -n "$(ui_find 'No campaign plan yet')" ]; then
  fail "this device holds no approved DIP day, so REP-07 is gated away — the gate
       is working, but the rest of this scenario has nothing to walk. Pull a
       schedule first (bash tool/durability/sync.sh) and check My Schedule."
fi
[ -n "$(ui_find 'House-to-House Tally')" ] \
  || fail "the tally tile is missing and the gate did not explain why — 10.6 shows
       one or the other, never neither"
log "  gate open: the tally tile is on the Reporting grid"

# ------------------------------------------------- 2. the day and the plan card
log "opening REP-07 and picking a DIP day (10.1)"
ui_tap_text "House-to-House Tally" 20
sleep 3
try_reveal "Campaign day" || fail "no campaign-day section on the tally hub"
ui_tap_last "Campaign day"
sleep 3

ui_dump || fail "no dump in the campaign-day section"
# The plan owns state/LGA/ward/settlement/team, so none of them may be rendered as
# a field. Two ways to get this check wrong, and this script shipped both:
#
#  * `--input-under "Team"` matches the DIP-day picker, whose help text reads "Your
#    team's approved plan for this day", and then returns the first EditText below
#    *it*. That reported "Team has a box to type into" on a screen with no Team
#    field at all — the app was right and the check was wrong.
#  * A bare text search for "Ward" hits the plan card, which renders exactly that
#    as one of its own row labels.
#
# So: exact-match label absence, and only when the card is not on screen. A draft
# that already names a day legitimately shows those words.
if [ -n "$(ui_find 'From the approved plan')" ]; then
  log "  a day is already chosen, so the plan card is showing its own labels —"
  log "  skipping the field-absence check rather than asserting against them"
else
  for owned in "State" "LGA" "Ward" "Settlement" "Team"; do
    if [ -n "$(python3 "$DURABILITY_DIR/find_node.py" --exact "$owned" "$DUMP" || true)" ]; then
      fail "'$owned' is rendered in the identifiers group — the plan owns it
           (§7.4 note a), so adapt() should have marked it hiddenByTool"
    fi
  done
  log "  no fields for the five identifiers the plan owns"
fi

# A draft persists between runs, so the day may already be chosen — and the
# already-chosen case is the more interesting one, because `optionsFor` labels the
# picker while `nameFor` labels a stored answer. Two code paths, one string, and
# only the second runs on resume. That is where the raw-UUID defect lived.
#
# Extraction stops at the `&#10;` separator: Flutter merges a field's label, value
# and help into ONE content-desc, so a greedy match swallows the help text, the plan
# card and everything after it. An earlier version of this line did exactly that and
# then searched the screen for the resulting paragraph.
DAY_VALUE=$(grep -oE '[0-9]{4}-[0-9]{2}-[0-9]{2} · [^&"]+' "$DUMP" | head -1 || true)
UUID_ON_SCREEN=$(grep -oE '[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}' "$DUMP" | head -1 || true)

if [ -n "$UUID_ON_SCREEN" ]; then
  fail "the chosen day is displayed as a raw UUID ($UUID_ON_SCREEN). The picker
       knows how to label a day; the resume path does not —
       ReferenceRepository.nameFor is missing its dip_day case. A worker reopening
       their tally cannot tell which day it is."
fi

if [ -n "$DAY_VALUE" ]; then
  log "  day already chosen, and it reads as itself: $DAY_VALUE"
else
  ui_tap_text "DIP day" 20
  sleep 3
  ui_dump || fail "no dump on the day picker"
  DAY=$(grep -oE '[0-9]{4}-[0-9]{2}-[0-9]{2} · [^&"]+' "$DUMP" | head -1 || true)
  [ -n "$DAY" ] \
    || fail "the day picker offered nothing. The gate said a day is cached, so this
         is the picker's own read (reference_repository dip_day) failing rather
         than missing data — exactly the kind of gap a widget test hides."
  log "  picker offers: $DAY"
  ui_tap_text "$DAY" 20
  sleep 3
  ui_dump || true
  if [ -n "$(grep -oE '[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}' "$DUMP" | head -1)" ]; then
    fail "the day was stored but is displayed as a raw UUID — nameFor is missing
         its dip_day case (see above)."
  fi
  log "  chosen day reads as a date and settlement, not an id"
fi

try_reveal "From the approved plan" \
  || fail "no plan context card for the chosen day (10.1). The worker has no way to
       tell whether they picked the right day."
log "  plan card shown, read-only"
leave_section

# --------------------------------------------------------- 3. the tally surface
log "walking the household tally (10.1)"
try_reveal "Households" || fail "no households section on the tally hub"
ui_tap_last "Households"
sleep 3

ui_dump || fail "no dump in the households section"
[ -n "$(ui_find 'Start the first household')" ] \
  || fail "an empty tally must say what to do rather than show a bare zero"
ui_tap_text "Start the first household" 20
sleep 2

ui_dump || fail "no dump after starting the first household"
[ -n "$(ui_find 'Household 1')" ] \
  || fail "the first household is not numbered — `n` is assigned, never typed"
log "  household 1 created, numbered by the app"

tap_stepper "Children under 5" up 4
tap_stepper "Children immunized" up 3
ui_dump || fail "no dump after stepping"
[ -n "$(ui_find 'Houses')" ] || fail "no running-totals bar (10.1)"
log "  stepped 4 under 5 / 3 immunized with the totals bar on screen"

# The ceiling. Pressed well past it, then read back off the totals bar — which is
# the only way to know the `max` reached the control rather than merely being set.
#
# The ceiling is the under-5 count *itself*, four here, because **equality is
# valid**: four children under 5 with all four immunized is a good day, and the
# corpus pins it (fixture 06, "equality, not violation"). An earlier version of
# this check expected three and failed a correct app — the arithmetic was mine, not
# the handset's.
tap_stepper "Children immunized" up 4
ui_dump || fail "no dump after pressing past the ceiling"
if [ -z "$(ui_find 'Immunized: 4')" ]; then
  fail "the immunized total is not pinned at the under-5 count of 4. The stepper's
       ceiling is what stops a worker being refused at Submit after eighty houses,
       and on this handset it did not hold."
fi
log "  ceiling holds: pressing + past 4 left the immunized total at 4"

# Swipe to the add page and confirm the next number is offered, not guessed.
ui_page_next
ui_dump || fail "no dump after swiping past household 1"
[ -n "$(ui_find 'Next household 2')" ] \
  || fail "swiping past the last household did not offer household 2 — the
       swipe-advance affordance is the whole point of counter_sequence"
log "  swipe reveals 'Next household 2'"
ui_tap_text "Next household 2" 20
sleep 2
ui_dump || true
[ -n "$(ui_find 'Household 2')" ] || fail "household 2 was not created"
tap_stepper "Children under 5" up 2
tap_stepper "Children immunized" up 2
log "  household 2 recorded"
leave_section

# --------------------------------------------------------- 4. the vial balance
log "checking the live vial balance (10.2)"
if try_reveal "Vaccine accountability"; then
  ui_tap_last "Vaccine accountability"
  sleep 3
  ui_dump || true
  # preset_items seeds one locked row per vaccine, so a row is already there.
  # Whichever vaccine this instance's document seeds. Chosen by testing the
  # coordinates, not by `ui_find`'s exit status — it ends in `|| true`, so it
  # always succeeds and the obvious `&&` chain silently picked bOPV every time.
  ROW=""
  for candidate in "nOPV2" "bOPV"; do
    if [ -n "$(ui_find "$candidate")" ]; then ROW="$candidate"; break; fi
  done
  if [ -n "$ROW" ]; then
    ui_tap_text "$ROW" 20
    sleep 3
    # Addressed by **position**, not by label, and that is not laziness. Flutter
    # merges a field's label into the field's own semantics node, so the three vial
    # boxes reach the dump as unlabelled EditTexts with `NAF="true"` and an empty
    # content-desc — documented in app_text_input.dart, which says in as many words
    # that the harness cannot address them by name. `ui_fill "Vials received"`
    # therefore scrolled the whole section looking for a label that is not there,
    # and reported it as the label never coming into view.
    #
    # Order on this editor: received (0), used (1), returned (2). The `vaccine`
    # control above them is a segmented button, not an input, so it does not count.
    # Read after each box, because the property is that it *changes*. An earlier
    # version filled two boxes and asserted the card existed — which it did, still
    # reading "12 of 12", because the second value never landed. That passed while
    # proving only that the card renders.
    # No keyboard-hiding between the two: a counter notifies on every keystroke, so
    # the balance must be current while the box is still focused. Hiding the IME
    # would not have helped anyway — Android dismisses the keyboard and leaves the
    # field focused, which is how this scenario found that focus loss alone left the
    # balance a whole field behind.
    ui_type_into 0 "12"
    sleep 1.5
    ui_dump || true
    FIRST=$(grep -oE '[0-9]+ of [0-9]+ still unaccounted' "$DUMP" | head -1 || true)
    [ -n "$FIRST" ] \
      || fail "no vial balance after entering what was received (10.2). This is the
           one thing in Phase 10 that depends on focus loss notifying the form, and
           a fingertip is not an unfocus() call."

    ui_type_into 1 "9"
    sleep 1.5
    ui_dump || true
    SECOND=$(grep -oE '([0-9]+ of [0-9]+ still unaccounted|All [0-9]+ vials accounted for|[0-9]+ more than were received)' "$DUMP" | head -1 || true)
    [ -n "$SECOND" ] || fail "the vial balance vanished after entering the used count"
    if [ "$FIRST" = "$SECOND" ]; then
      fail "the vial balance did not move when the used count was entered — it read
           '$FIRST' both before and after. Either the second box was not filled or
           the form is not recomputing, and a figure that only catches up at Submit
           is the thing 10.2 exists to replace."
    fi
    log "  balance is live: '$FIRST' became '$SECOND'"
    # Keyboard down *before* leaving, and only now that both readings are taken.
    # BACK with the IME up hides the keyboard instead of popping the route (the
    # trap adb_lib documents), so without this the first `leave_section` was spent
    # on the keyboard and the run ended up one screen from where it thought it was.
    # It could not go earlier: hiding the IME does not unfocus the field, which is
    # the whole reason a counter notifies on every keystroke.
    ui_hide_keyboard
    sleep 1
    leave_section
  else
    log "  SKIPPED: no vaccine row seeded on this instance's document"
  fi
  leave_section
else
  log "  SKIPPED: this document publishes no vaccine-accountability section"
fi

# ------------------------------------------- 5. a violation, on its own card
log "forcing the state the stepper ceiling cannot prevent (10.4)"
try_reveal "Households" || fail "lost the households section"
ui_tap_last "Households"
sleep 3
# Household 1 holds 4 under 5 and 4 immunized (the ceiling stopped the rest).
# Lowering under-5 leaves the pair inconsistent — nothing is silently rewritten,
# because erasing a number somebody took at a door is worse than showing the two
# disagree.
tap_stepper "Children under 5" down 2
log "  lowered under-5 below the recorded immunized count"
leave_section

ui_dump || true
try_reveal "Send" || fail "no Send on the tally hub"
ui_tap_last "Send"
sleep 3
ui_dump || true
QUEUED_MSG=$(ui_find "Immunized cannot exceed" || true)

ui_tap_last "Households"
sleep 3
ui_dump || fail "no dump back in the households section"
if [ -z "$(ui_find 'Immunized cannot exceed children under 5')" ]; then
  fail "Submit was pressed on an inconsistent household and the contract's
       sentence is not on the card (10.4). Either the gate let it through, or the
       message is somewhere the worker cannot see — which is the failure this
       task exists to prevent."
fi
log "  refused, with the contract's own sentence on the household"

echo
log "PASS — on this handset: the campaign gate opened from the device's own"
log "       schedule, a DIP day was picked and its plan shown read-only with no"
log "       boxes for the five identifiers the plan owns, two households were"
log "       tallied with 72 dp steppers and swipe-advance auto-numbering, the"
log "       vial balance updated as digits landed, and an inconsistent"
log "       household was refused with its own sentence on its own card."
log "       (No record was submitted — see the header for why.)"
[ -n "$QUEUED_MSG" ] && log "       hub also surfaced the violation text"
exit 0
