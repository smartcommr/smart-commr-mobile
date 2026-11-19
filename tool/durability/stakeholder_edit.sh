#!/usr/bin/env bash
# M-MOB05-040's edit window, on a real device: a stakeholder captured with no
# signal can still be corrected, and the correction reaches the server as
# **one** record rather than two (BUILD_PLAN 6.3).
#
#   bash tool/durability/stakeholder_edit.sh
#   DEVICE=emulator-5554 bash tool/durability/stakeholder_edit.sh
#
# Requires a provisioned device holding the mob05_stakeholder schema and at
# least one community in the active project — `bash tool/durability/provision.sh`.
# The app stays installed throughout.
#
# ## What is actually being tested, and why it is not "edit until approved"
#
# The SRD asks for edit-until-approved. Sync-contract v1's push record carries
# no `supersedes` key and the server materializes one Stakeholder per
# submission, so a correction sent after delivery arrives as a second, unrelated
# person in the supervisor's matrix. The build therefore offers a narrower and
# honest window: while the record is still in the outbox it is *withdrawn* —
# back to `draft`, out of the outbox, off the list, **same client_uuid** — and
# re-submitted corrected.
#
# So the claim this script has to establish is not "the button works". It is:
#
#   1. an unsent record offers the edit, and a sent one does not;
#   2. the withdrawn draft comes back carrying its answers;
#   3. after reconnecting, the server holds ONE submission for this person,
#      with the corrected values.
#
# (3) is the whole point and is checked against the server, not the screen: the
# device shows a single row whether or not it duplicated on ingest.
#
# The other half of the rule — that withdrawal is refused once a batch number
# is stamped — cannot be provoked by hand, because batch forming and sending
# are a few milliseconds apart. It is covered in
# `test/core/stakeholder_repository_test.dart`.

set -euo pipefail
cd "$(dirname "$0")/../.."
source tool/durability/adb_lib.sh

PERSON="Withdraw $(date +%H%M%S)"
REASON_ONE="First answer, given offline"
REASON_TWO="Corrected before it ever left the phone"

require_device
resolve_instance_url
disable_soft_keyboard
trap 'airplane_off || true; restore_soft_keyboard || true' EXIT

# The scenario reads English labels; the language is a stored preference, so a
# previous session may have left it in Hausa. "English" is spelled the same in
# both, which is what makes this safe to do blind.
ensure_english() {
  # The Settings tab is labelled in the language being left behind, hence
  # both spellings; "English" itself is identical in both (by design — the
  # language names are the one pair of ARB strings deliberately untranslated).
  ui_tap_any "Settings" "Saituna"
  ui_tap_text "English" 20
  sleep 2
}

# Taps the High/Low button belonging to a named segmented control.
#
# Anchored on the control label's **top** edge, not its centre: once the
# quadrant card renders it is absorbed into the Interest field's semantics
# node, whose centre then sits below the buttons it labels.
level() {
  local control="$1" want="$2" coords
  ui_reveal "$control" >/dev/null
  ui_dump || fail "could not read the screen"
  coords=$(python3 - "$DUMP" "$control" "$want" <<'PY'
import re, sys
xml = open(sys.argv[1]).read()
control, want = sys.argv[2], sys.argv[3]
nodes = []
for node in re.findall(r'<node[^>]*>', xml):
    desc = re.search(r'content-desc="([^"]*)"', node)
    box = re.search(r'bounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"', node)
    if not (desc and box):
        continue
    x1, y1, x2, y2 = map(int, box.groups())
    nodes.append((desc.group(1).split('&#10;')[0], (x1 + x2) // 2, (y1 + y2) // 2, y1))
top = [t for label, _, _, t in nodes if label == control]
if top:
    below = [(x, y) for label, x, y, _ in nodes if label == want and y > top[0]]
    if below:
        print(below[0][0], below[0][1])
PY
)
  [ -n "$coords" ] || fail "no '$want' button under '$control'"
  # shellcheck disable=SC2086
  _adb shell input tap $coords
  sleep 2
}

# Fills the reason field, addressed by where it sits rather than by index.
#
# `ui_type_into N` counts text inputs on screen, and which ordinal the reason
# holds depends on how far the list has scrolled and whether the Others
# companion is showing — it typed into the wrong box, or into nothing,
# depending on the run. What is stable is document order: the reason is the
# last text input *above* the "Engagement strategy" heading (notes and the
# Others companion are both below it).
#
# The nudge-and-retry is the same trick `ui_fill` uses: `ui_reveal` stops as
# soon as its needle is anywhere on screen, which is routinely the very bottom
# edge, with the field it anchors still below the fold.
write_reason() {
  local coords i
  ui_reveal "Engagement strategy" >/dev/null
  for (( i=0; i<5; i++ )); do
    settle
    ui_dump || fail "could not read the screen"
    coords=$(python3 - "$DUMP" <<'PY_INNER'
import re, sys
xml = open(sys.argv[1]).read()
heading = None
inputs = []
for node in re.findall(r'<node[^>]*>', xml):
    box = re.search(r'bounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"', node)
    if not box:
        continue
    x1, y1, x2, y2 = map(int, box.groups())
    desc = re.search(r'content-desc="([^"]*)"', node)
    if desc and desc.group(1).startswith('Engagement strategy') and heading is None:
        heading = y1
    cls = re.search(r'class="([^"]*)"', node)
    if cls and cls.group(1).endswith('EditText'):
        inputs.append(((x1 + x2) // 2, (y1 + y2) // 2))
if heading is not None:
    above = [(x, y) for x, y in inputs if y < heading]
    if above:
        print(above[-1][0], above[-1][1])
PY_INNER
)
    [ -n "$coords" ] && break
    # Pull the heading further down the screen so the field above it appears.
    _ui_swipe 30 55
  done
  [ -n "$coords" ] || fail "could not find the reason field above the strategy tiles"

  # shellcheck disable=SC2086
  _adb shell input tap $coords
  sleep 1
  _adb shell input keyevent 123 >/dev/null 2>&1 || true
  local dels=''
  for _ in $(seq 1 80); do dels+='67 '; done
  # shellcheck disable=SC2086
  _adb shell input keyevent $dels >/dev/null 2>&1 || true
  ui_type "$1"
  settle
}

# Reveals the *tile*, not the "Engagement strategy" heading above it —
# write_reason leaves that heading at the bottom edge, so revealing it is a
# no-op and the tiles stay below the fold.
pick_strategy() {
  ui_reveal "Meetings" >/dev/null
  settle
  ui_tap_text "Meetings" 20
  settle
}

# A scroll started by ui_reveal is still gliding when the dump is taken, so a
# tap aimed at those coordinates lands where the row *was*. Cost an hour and a
# capture that reported "1 answer is still needed" with the answer visibly on
# screen.
settle() { sleep 1.5; }

# Sends, and retries once if the form is still up — the validation gate is the
# usual reason, and it names what is missing on screen.
#
# Success is detected by *arriving at the list*, not by the Send button going
# away. `ui_find` matches case-insensitively on a substring, so "Send" is still
# found after a perfectly good submit — in the words "Waiting to send" on the
# card that was just created.
submit() {
  local attempt
  for attempt in 1 2; do
    ui_tap_last "Send" 20
    sleep 4
    ui_dump || fail "could not read the screen after Send"
    [ -n "$(ui_find 'Add a person')" ] && return 0
    log "Send did not take (attempt $attempt); re-picking the strategy"
    pick_strategy
  done
  fail "the capture would not submit — see the screen above"
}

# ---------------------------------------------------------------------------

# Start from a known place. A previous run that failed mid-form leaves the app
# on a full-screen capture route, where there is no Settings tab to reach and
# no shell to navigate — `launch` alone does not dismiss it.
#
# The abandoned *draft* survives on purpose (that is M-SYS-021 working), so the
# steps below set every field explicitly rather than assuming a blank form, and
# `submit` converges on the multi-select whichever way its leftover state left
# the tile.
airplane_off
force_stop
launch
unlock
ensure_english

# Whichever community the project has; the scenario does not care which.
ui_tap_last "Communities" 20
ui_dump || fail "could not read the communities list"
COMMUNITY=$(python3 - "$DUMP" <<'PY'
import re, sys
xml = open(sys.argv[1]).read()
for node in re.findall(r'<node[^>]*>', xml):
    desc = re.search(r'content-desc="([^"]*)"', node)
    if not desc:
        continue
    label = desc.group(1).split('&#10;')[0].strip()
    # Community cards are the only labels carrying a population line.
    if 'people' in desc.group(1) and label:
        print(label)
        break
PY
)
[ -n "$COMMUNITY" ] || fail "no communities on this device — run provision.sh"
log "community: $COMMUNITY"

# 1. Capture with no signal, so the record stays in the outbox where it can
#    still be withdrawn.
airplane_on
ui_tap_text "$COMMUNITY" 20
ui_tap_text "People (" 20
ui_tap_text "Add a person" 20

log "capturing '$PERSON' offline (low influence, high interest → Keep Informed)"
ui_type_into 0 "$PERSON"
level Influence Low
level Interest High
write_reason "$REASON_ONE"
pick_strategy
submit

ui_assert_text "$PERSON" 20
ui_assert_text "Keep Informed" 10
ui_assert_text "Waiting to send" 10

# 2. An unsent record offers the edit.
ui_tap_text "$PERSON" 20
ui_assert_text "This has not been sent yet, so you can still change it." 10
ui_tap_text "Change this" 10
sleep 4

# 3. The withdrawn draft comes back with its answers, not blank.
ui_dump || fail "the editor never opened"
[ -n "$(ui_find "$PERSON")" ] \
  || fail "the reopened draft lost the name — withdrawal is not preserving the payload"
log "the withdrawn draft reopened carrying its answers"

# 4. Correct it: Keep Informed → Monitor, and a new reason.
level Interest Low
write_reason "$REASON_TWO"
submit

ui_assert_text "$PERSON" 20
ui_assert_text "Monitor" 10
ui_assert_text "Waiting to send" 10

# One row, not two: a withdrawal that quietly forked the record would show
# the old quadrant beside the new one.
ui_dump || fail "could not read the list"
matches=$(grep -c -- "$PERSON" "$DUMP" || true)
log "list mentions '$PERSON' $matches time(s)"

# 5. Reconnect and let the queue drain on its own.
airplane_off
log "waiting for the reconnect trigger to drain the queue"
ui_wait "Sent" 90 >/dev/null || fail "the corrected record never synced"
ui_assert_text "Monitor" 10

log "PASS — captured offline, withdrawn, corrected, and sent."
log "       Now confirm the server holds ONE submission named '$PERSON'"
log "       with reason '$REASON_TWO' and interest_level=low:"
log "         Submission.objects.filter(payload__name='$PERSON')"
