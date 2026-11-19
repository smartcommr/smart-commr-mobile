#!/usr/bin/env bash
# MOB-09 Section H in Hausa, at the device's own font metrics (M-SYS-040/041).
#
#   bash tool/durability/needs_hausa.sh
#
# **Why this cannot be a widget test.** `test/widgets/hausa_layout_test.dart`
# already boots the whole app in Hausa at 360×640 and fails on a `RenderFlex`
# overflow — a real gate, and it caught the 62 px class of break in Phase 6. But
# widget tests measure text with a **test font**, not the device's, so a clip of a
# few pixels stays invisible until a real handset renders it (Phase 3B gotcha 4:
# a 5.8 px tile clip only ever appeared in an attached run).
#
# Section H is where Phase 7 put its longest strings, and Hausa runs ~20% longer:
# five score bars each carrying a pictogram + label + percentage on one line, two
# notice cards whose bodies are full sentences, and five drag rows with a 32 dp
# badge, a pictogram, a label and a 48 dp handle. Every one of those is a Row on a
# 360 dp screen.
#
# **How an overflow is detected here.** Flutter reports one to the console, not to
# the widget tree, so no `uiautomator` dump can show it — this greps logcat for
# the framework's own message. That is the only signal available on a device where
# FLAG_SECURE also rules out a screenshot.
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

# Both spellings, because the tab that switches the language is itself labelled in
# the language being left.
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
  # Flutter's own wording for the whole family: "A RenderFlex overflowed by
  # 12 pixels on the right", plus the bare "overflowed" a few render objects use.
  _adb logcat -d 2>/dev/null | grep -ciE "overflowed|RenderFlex overflow" || true
}

force_stop
launch
unlock

log "switching the app to Hausa"
set_language "Hausa"

# From here the app speaks Hausa, so every label below is the Hausa one. The
# DOCUMENT's own labels stay English — MOB-09 publishes every `ha` string empty,
# which is the open M-SYS-040 data gap and not a layout fault (docs/l10n/README.md).
_adb logcat -c
log "walking Section H with the log cleared"

ui_tap_any "Tattara" "Capture" >/dev/null
sleep 2
# The tool TILE is localized (ARB `toolNeedsAssessment`), so in Hausa it reads
# "Bukatun Al'umma". The section labels *inside* are not: those come from the
# document, which publishes every `ha` string empty, so they stay English. Both
# spellings are listed because this script has to run whichever language the
# device was left in.
ui_tap_any "Bukatun Al'umma" "Needs Assessment" >/dev/null

# One answer so the bars and the confirm card render at full length.
ui_reveal "Protection" >/dev/null || fail "Protection section not on the hub"
sleep 1.5
ui_tap_last "Protection"
ui_dump || fail "no dump in the Protection section"
YES=$(python3 "$DURABILITY_DIR/find_node.py" --exact --nth 0 "Ee" "$DUMP" || true)
[ -n "$YES" ] || YES=$(python3 "$DURABILITY_DIR/find_node.py" --exact --nth 0 "Yes" "$DUMP" || true)
[ -n "$YES" ] || fail "no Yes/Ee control in the Protection section"
# shellcheck disable=SC2086
_adb shell input tap $YES
sleep 1.5
_adb shell input keyevent KEYCODE_BACK
sleep 2

log "opening Section H"
ui_reveal "Priority ranking" >/dev/null || fail "Section H never came into view"
sleep 1.5
ui_tap_last "Priority ranking"
sleep 2

# The bars and the "confirm" notice card, in Hausa.
try_reveal "Doguwar layi" \
  || fail "the deficit explainer sentence is not on screen in Hausa"
log "  saw the explainer: 'Doguwar layi na nufin akwai ƙarin rashi…'"
try_reveal "Tabbatar da fifiko" || fail "no Hausa confirm action"
log "  saw the confirm card and action"

# Confirm, which swaps the amber card for the settled one and reveals five rows.
ui_tap_last "Tabbatar da fifiko"
sleep 2
try_reveal "An tabbatar da fifiko" || fail "no Hausa confirmed card"
log "  saw the confirmed card: 'An tabbatar da fifiko'"

# Scroll the whole section end to end BEFORE counting: only *built* widgets can
# overflow, so a row that never scrolled into view cannot report one.
for _ in 1 2 3; do ui_scroll_down; done
ui_dump || fail "no dump on Section H"
ROWS=$(python3 "$DURABILITY_DIR/rank_rows.py" "$DUMP" | grep -c . || true)
for _ in 1 2 3; do ui_scroll_up; done
sleep 2
log "  ranking rows rendered: $ROWS"

# ------------------------------------------------------------------ the verdict
# Read the log BEFORE touching anything else, so the count covers only the walk.
COUNT=$(overflow_count)

# Back to English, via a relaunch rather than by navigating. The walk ends on a
# full-screen capture route, which has no shell and therefore no Settings tab —
# a single BACK lands on the section hub, where "Saituna" does not exist. Same
# reason every scenario here starts with force_stop.
log "switching back to English so the next run is not stranded"
force_stop
launch
unlock
set_language "English" || true

echo
if [ "$COUNT" -gt 0 ]; then
  _adb logcat -d 2>/dev/null | grep -iE "overflowed" | head -5
  fail "$COUNT overflow message(s) while rendering Section H in Hausa — the
       lines above name the widget and the pixel count. This is the class of
       break the widget gate cannot see, because it measures with a test font."
fi

log "PASS — Section H renders in Hausa at the device's own font metrics with no"
log "       overflow: the explainer, both notice cards and $ROWS drag rows."
log "       (Section and question labels stay English — MOB-09 publishes empty"
log "        \`ha\` strings, the open M-SYS-040 data gap, not a layout fault.)"
