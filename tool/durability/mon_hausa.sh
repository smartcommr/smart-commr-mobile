#!/usr/bin/env bash
# MON-02 and MON-04 in Hausa, at the device's own font metrics (M-SYS-040/041).
#
#   bash tool/durability/mon_hausa.sh
#
# The Phase 9 counterpart to `needs_hausa.sh`, and it exists for the same reason:
# `test/widgets/hausa_layout_test.dart` boots the app in Hausa at 360×640 and
# fails on a `RenderFlex` overflow, but widget tests measure text with a **test
# font**. A clip of a few pixels stays invisible until a real device renders it
# (Phase 3B gotcha 4: a 5.8 px tile clip only ever appeared in an attached run).
#
# **What Phase 9 put at risk.** Three new surfaces, each a Row of long Hausa on a
# narrow screen:
#
#   * the paper-path card under MON-04's session name — a title, a body sentence
#     and a camera action, plus the blank-title notice that replaces the body
#     when there is nothing to name the photograph after;
#   * `_CountBadge` on MON-02's focus-area list and MON-04's attendee list — a
#     count that sits on the same line as a label Hausa runs ~20% longer than;
#   * the per-card done tick, which adds a fixed 24 dp to a row whose text was
#     already the widest thing on the screen.
#
# **How an overflow is detected here.** Flutter reports one to the console, not
# to the widget tree, so no `uiautomator` dump can show it — this greps logcat
# for the framework's own message. That is the only signal available on a device
# where FLAG_SECURE also rules out a screenshot.
#
# **Section and question labels stay English on purpose.** `mon02_supervision`
# and `mon04_attendance` publish every `ha` string empty, exactly as MOB-09 does
# — the open M-SYS-040 data gap (docs/l10n/README.md), not a layout fault. So
# this script asserts on the *chrome*, which is ours, and navigates by the
# English section names, which are the document's.
#
# The run ends by switching back to English. A scenario that leaves the app in
# Hausa strands the next one, because `unlock` and every label-based tap would be
# looking for the wrong words (the Phase 6 harness lesson).
set -euo pipefail
cd "$(dirname "$0")/../.."
source tool/durability/adb_lib.sh

require_device
disable_soft_keyboard
trap 'restore_soft_keyboard || true' EXIT

# Scroll a needle into view from wherever the form happens to be sitting.
# Self-contained rather than shared: the sibling scripts each grew their own
# budget, and a 21-row list needs a bigger one than a three-section hub.
SCROLL_BUDGET=${SCROLL_BUDGET:-8}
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

# Back out of a capture section to its hub. The section route is full-screen and
# has no shell, so there is no tab to tap — BACK is the only way up.
leave_section() { _adb shell input keyevent KEYCODE_BACK; sleep 2.5; }

open_tool() {
  ui_tap_any "Tattara" "Capture" >/dev/null; sleep 2
  ui_tap_any "Sa ido" "Monitoring" >/dev/null; sleep 2
  ui_tap_any "$1" "$2" >/dev/null; sleep 3
}

force_stop
launch
unlock

log "switching the app to Hausa"
set_language "Hausa"

_adb logcat -c
log "walking MON-02 and MON-04 with the log cleared"

# ----------------------------------------------------------------- MON-02
log "MON-02 — Ziyarar Kulawa"
open_tool "Ziyarar Kulawa" "Supervision Visit"

# The hub's own progress line is ours, so it is in Hausa even though the three
# section names under it are the document's and stay English.
try_reveal "Sashe" || fail "no Hausa progress line on the MON-02 hub"
log "  hub progress line reads in Hausa"

for section in "Visit details" "Focus areas" "Closing"; do
  try_reveal "$section" || fail "MON-02 section '$section' never came into view"
  ui_tap_last "$section"
  sleep 3
  # End to end before counting: only *built* widgets can overflow, so a row that
  # never scrolled into view cannot report one.
  ui_scroll_bottom
  ui_scroll_top
  log "  walked '$section'"
  leave_section
done

# ----------------------------------------------------------------- MON-04
log "MON-04 — Halarta"
force_stop; launch; unlock
open_tool "Halarta" "Attendance"

try_reveal "Session" || fail "MON-04 has no session section"
ui_tap_last "Session"
sleep 3

# The paper-path card, which is the whole of Phase 9's new capture surface. It
# renders unconditionally — gating it on the session name was the Phase 8 seam
# lesson relearned the hard way — so it is here on a blank form.
try_reveal "An sa hannu a takarda ne?" \
  || fail "the paper-path card is not on screen in Hausa"
log "  saw the paper card: 'An sa hannu a takarda ne?'"

# Tapping it with no session name must explain what is missing rather than open
# a camera onto an unnameable photograph.
#
# Dumped immediately, with no settle sleep, because the notice is a SnackBar and
# `ui_dump` is itself a ~2.5 s instrument (uiautomator writes the tree to
# /sdcard, then it is `cat`-ed back over adb). A default SnackBar lives 4 s, so
# `sleep 2.5; ui_dump` finishes reading at roughly the moment it disappears and
# the assertion fails for the tool's latency rather than the app's behaviour.
# That misread cost an afternoon here: the notice was called a defect twice
# before the dumps were timestamped.
ui_tap_last "An sa hannu a takarda ne?"
if ui_dump && [ -n "$(ui_find "Ka fara ba wa taron suna")" ]; then
  log "  blank title refused in Hausa: 'Ka fara ba wa taron suna, sannan…'"
else
  fail "tapping the paper card with no session name said nothing in Hausa —
       the worker is left with a control that does not respond"
fi

ui_scroll_bottom
ui_scroll_top
leave_section

try_reveal "Attendees" || fail "MON-04 has no attendee section"
ui_tap_last "Attendees"
sleep 3
ui_scroll_bottom
ui_scroll_top
log "  walked the attendee list"
leave_section

# ------------------------------------------------------------------ the verdict
# Read the log BEFORE touching anything else, so the count covers only the walk.
COUNT=$(overflow_count)

log "switching back to English so the next run is not stranded"
force_stop
launch
unlock
set_language "English" || true

echo
if [ "$COUNT" -gt 0 ]; then
  _adb logcat -d 2>/dev/null | grep -iE "overflowed" | head -5
  fail "$COUNT overflow message(s) while rendering MON-02/MON-04 in Hausa — the
       lines above name the widget and the pixel count. This is the class of
       break the widget gate cannot see, because it measures with a test font."
fi

log "PASS — MON-02's three sections and MON-04's two render in Hausa at the"
log "       device's own font metrics with no overflow, and the paper-path card"
log "       both appears and refuses a nameless photograph in Hausa."
log "       (Section and question labels stay English — both documents publish"
log "        empty \`ha\` strings, the open M-SYS-040 data gap, not a layout fault.)"
