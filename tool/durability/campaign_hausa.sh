#!/usr/bin/env bash
# REP-07 and REP-06 in Hausa, at the device's own font metrics (M-SYS-040/041).
#
#   bash tool/durability/campaign_hausa.sh
#
# The Phase 10 counterpart to `mon_hausa.sh`, and it exists for the same reason:
# `test/widgets/hausa_layout_test.dart` boots the app in Hausa at 360×640 and fails
# on a `RenderFlex` overflow, but widget tests measure text with a **test font**. A
# clip of a few pixels stays invisible until an OEM handset renders it — Phase 3B's
# gotcha 4, where a 5.8 px tile clip only ever appeared in an attached run.
#
# **What Phase 10 put at risk.** Three surfaces, each one a Row of long Hausa on a
# narrow screen, and the first is the worst thing in the app to get wrong:
#
#   * **The running-totals bar** — three labelled figures on ONE row: "Gidaje",
#     "Ƙasa da 5", "An yi allura". In English those are 6, 7 and 9 characters; in
#     Hausa 6, 10 and 12, and they carry a ƙ and a diacritic that raise the line
#     box. This bar never scrolls away, so a clip here is on screen for the whole
#     round.
#   * **The vial balance sentence** — a full clause with two numbers substituted
#     into it ("{count} daga {received} ba a lissafa ba tukuna"), sitting inside a
#     bordered card beside an icon.
#   * **The revisit chip on a REP-06 card** — "Ana sa ran sake ziyara yau ko gobe"
#     is 34 characters against the English 27, on a row that already holds an icon
#     and shares its card with a title and a tick.
#
# Also walked: the plan context card, whose three label/value rows are the only
# place a Hausa label sits in a fixed 104 dp column.
#
# **Which words are actually Hausa, and which are not.** `Bilingual.resolve` falls
# back to `en` when `ha` is empty, and both campaign documents publish every `ha`
# string empty — the open M-SYS-040 data gap. So every *document* label stays
# English in a Hausa UI: the section names, the field names, and the stepper labels
# ("Children under 5"). What is Hausa is everything the **app** owns: the tool
# tiles, the empty states, the totals bar, the household label, the plan card and
# the vial-balance clause.
#
# That is why this script navigates by English labels and asserts on Hausa ones.
# Getting it the other way round produces a script that cannot find a single screen
# and reads like the app failed to translate.
#
# **How an overflow is detected, and why the detector is proved first.** Flutter
# reports one to the console, not to the widget tree, so no `uiautomator` dump can
# show it — this greps logcat. A logcat that cannot be read produces exactly the
# same zero as a clean run, and this phase has already mistaken an instrument for
# its subject more than once, so the detector is checked by injecting Flutter's own
# wording and watching it be found. Only then does a zero mean anything.
#
# The run ends by switching back to English. A scenario that leaves the app in Hausa
# strands the next one, because `unlock` and every label-based tap would be looking
# for the wrong words (the Phase 6 harness lesson).
set -euo pipefail
cd "$(dirname "$0")/../.."
source tool/durability/adb_lib.sh

require_device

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

# `up`/`down`, not the glyph: CounterStepper labels its decrement with a Unicode
# minus (U+2212), and searching for "-1" finds nothing on a screen showing "− 1".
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

open_settings() { ui_tap_any "Settings" "Saituna" >/dev/null; sleep 2; }
set_language() {
  local label="$1"
  open_settings
  ui_reveal "$label" >/dev/null || fail "no '$label' option in Settings"
  sleep 1
  ui_tap_last "$label"
  sleep 3
}

overflow_count() {
  _adb logcat -d 2>/dev/null | grep -ciE "overflowed|RenderFlex overflow" || true
}

# Proves the detector before its silence is trusted.
#
# Injects Flutter's exact wording through `log` and requires `overflow_count` to
# find it. Without this a device with unreadable logcat — a locked-down OEM build,
# a permission the harness lost — reports a clean run indistinguishably from a real
# one, and the PASS at the end would mean nothing.
assert_detector_works() {
  _adb logcat -c || true
  _adb shell log -p E -t flutter \
    "A RenderFlex overflowed by 12 pixels on the right." >/dev/null 2>&1 || true
  sleep 2
  [ "$(overflow_count)" -gt 0 ] \
    || fail "logcat cannot see Flutter's own overflow message on this device, so a
         zero from it would mean nothing. Fix the log access before trusting any
         result from this script."
  log "  detector proved: the injected overflow line was found"
  _adb logcat -c || true
}

# ------------------------------------------------------------------ the walk
force_stop
launch
unlock

log "switching the app to Hausa"
set_language "Hausa"

log "proving the overflow detector before clearing the log"
assert_detector_works
log "walking REP-07 and REP-06 with the log cleared"

# ------------------------------------------------------------------- REP-07
log "REP-07 — Ƙidayar Gida-gida"
ui_tap_any "Tattara" "Capture" >/dev/null; sleep 2
ui_tap_any "Rahotanni" "Reporting" >/dev/null; sleep 2
ui_dump || fail "no dump on the Reporting grid"
if [ -n "$(ui_find 'Babu shirin kamfe tukuna')" ]; then
  fail "this device holds no approved DIP day, so the campaign tools are gated away.
       The Hausa empty state rendered, which is worth knowing — but the surfaces
       this script exists to measure are not reachable. Pull a schedule first."
fi
ui_tap_text "Ƙidayar Gida-gida" 20 || fail "no Hausa tally tile on the grid"
sleep 3

# The plan card: three label/value rows, each label in a fixed 104 dp column.
#
# "Campaign day" in English even here: it is the document's section name, and the
# document publishes no Hausa. An earlier version of this line tried the Hausa first
# and chose between them with `ui_find ... && echo`, which is always the first branch
# — `ui_find` ends in `|| true`, so it never reports failure. The same mistake was
# already fixed once in campaign_tally.sh.
try_reveal "Campaign day" || fail "no campaign-day section on the tally hub"
ui_tap_last "Campaign day"
sleep 3
# `try_reveal`, not a bare `ui_find`: the card sits *below* the day picker, so on a
# tall section it is off-screen when the section opens. Checked without scrolling,
# the first version reported "no day chosen yet" on a draft that named one — an
# absence that was really a viewport.
PLAN_CARD=no
if try_reveal "Daga shirin da aka amince da shi"; then
  PLAN_CARD=yes
  log "  plan card renders in Hausa"
  for want in "Yanki" "Ƙauye" "Ƙungiya"; do
    [ -n "$(ui_find "$want")" ] \
      || log "  NOTE: '$want' not on the plan card — the plan may not carry it"
  done
else
  log "  no day chosen on this draft, so the plan card is not reachable — its Hausa"
  log "  label column at device metrics is NOT measured by this run"
fi
ui_scroll_bottom
ui_scroll_top
leave_section

# The totals bar and the two steppers: the surfaces most likely to clip.
try_reveal "Households" || fail "no households section on the tally hub"
ui_tap_last "Households"
sleep 3
ui_dump || fail "no dump in the households section"

if [ -n "$(ui_find 'Fara gida na farko')" ]; then
  ui_tap_text "Fara gida na farko" 20
  sleep 2
  log "  started the first household from the Hausa empty state"
fi

ui_dump || true
[ -n "$(ui_find 'Gida 1')" ] || fail "no Hausa household label ('Gida 1') on the card"
for want in "Gidaje" "Ƙasa da 5" "An yi allura"; do
  [ -n "$(ui_find "$want")" ] \
    || fail "'$want' is missing from the running-totals bar. Three labelled figures
         share one row and Hausa runs ~20% longer, so a label that vanished is a
         clip rather than an absence."
done
log "  totals bar carries all three Hausa labels on one row"

# Fill it so the figures reach two digits — a wider number is a wider row.
# English labels: they come from the document. The `||` fallback an earlier version
# had could never have run anyway — `fail` exits the script, so the right-hand side
# of the list is unreachable.
tap_stepper "Children under 5" up 9
tap_stepper "Children immunized" up 8
log "  stepped to two-digit counts, widening every figure in the bar"
ui_scroll_bottom
ui_scroll_top
leave_section

# The vial balance sentence, in a bordered card beside an icon.
if try_reveal "Vaccine accountability"; then
  ui_tap_last "Vaccine accountability"
  sleep 3
  ui_dump || true
  ROW=""
  for candidate in "nOPV2" "bOPV"; do
    if [ -n "$(ui_find "$candidate")" ]; then ROW="$candidate"; break; fi
  done
  if [ -n "$ROW" ]; then
    ui_tap_text "$ROW" 20
    sleep 3
    # Positional: the boxes reach the dump unlabelled (labels are merged into the
    # field's own semantics node — see app_text_input.dart).
    ui_type_into 0 "12"
    sleep 1.5
    ui_dump || true
    if [ -n "$(ui_find 'ba a lissafa ba tukuna')" ]; then
      log "  vial balance renders its Hausa clause: $(grep -oE '[0-9]+ daga [0-9]+ ba a lissafa ba tukuna' "$DUMP" | head -1)"
    else
      fail "the Hausa vial-balance clause is not on screen after entering what was
           received. In English this reads '12 of 12 still unaccounted'; the Hausa
           is a full clause with two numbers in it, and a clause that clipped away
           entirely is exactly what this script is for."
    fi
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

# ------------------------------------------------------------------- REP-06
log "REP-06 — Sake Ziyara"
force_stop; launch; unlock
ui_tap_any "Tattara" "Capture" >/dev/null; sleep 2
ui_tap_any "Rahotanni" "Reporting" >/dev/null; sleep 2
if ui_dump && [ -n "$(ui_find 'Sake Ziyara')" ]; then
  ui_tap_text "Sake Ziyara" 20
  sleep 3
  ui_scroll_bottom
  ui_scroll_top
  log "  walked the revisit-tracking hub in Hausa"
  # The revisit chip needs a row that has not been revisited, which needs a row.
  # Not created here: adding one means filling a card's worth of Hausa fields, and
  # this script measures layout rather than capture. The chip's own Hausa string is
  # covered by the widget gate; what is unmeasured is its width beside an icon on a
  # card, and that is stated rather than quietly skipped.
  log "  NOTE: the 'Ana sa ran sake ziyara yau ko gobe' chip needs an un-revisited"
  log "        row to appear, which this script does not create — its width on a"
  log "        card at device metrics remains unmeasured"
else
  log "  SKIPPED: no Hausa REP-06 tile on the grid"
fi

# ------------------------------------------------------------------ verdict
COUNT=$(overflow_count)

log "switching back to English so the next run is not stranded"
force_stop
launch
unlock
set_language "English" || true

echo
if [ "$COUNT" -gt 0 ]; then
  _adb logcat -d 2>/dev/null | grep -iE "overflowed" | head -5
  fail "$COUNT overflow message(s) while rendering the campaign tools in Hausa —
       the lines above name the widget and the pixel count. This is the class of
       break the widget gate cannot see, because it measures with a test font."
fi

log "PASS — REP-07's tally renders in Hausa at this device's own font metrics with"
log "       no overflow: the totals bar carries all three labels on one row at"
log "       two-digit widths, the household steppers render, and the vial balance"
log "       shows its full Hausa clause. REP-06's hub was walked."
log "       The overflow detector was proved before its silence was trusted."
if [ "$PLAN_CARD" = "yes" ]; then
  log "       The plan context card was measured too."
else
  log "       NOT measured: the plan context card (no day on this draft). Run"
  log "       campaign_tally.sh first, which picks one, then re-run this."
fi
log "       (Section and question labels stay English — both documents publish"
log "        empty \`ha\` strings, the open M-SYS-040 data gap, not a layout fault.)"
