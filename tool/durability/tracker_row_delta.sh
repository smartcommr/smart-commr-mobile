#!/usr/bin/env bash
# Phase 9 DoD — MON-01 row deltas end to end (M-MON01-020/030, FR-M-040).
#
# Three claims no widget test can settle, in order of how badly they would fail
# in the field:
#
#   1. A row edited with **no network** reaches the server as a row-scoped delta
#      and applies to the live tracker — the row_version steps, and the change is
#      on the row a supervisor reads on the web.
#   2. A delta computed against a row somebody else has **since changed** comes
#      back `STALE_ROW_VERSION`, and the handset shows the refreshed row rather
#      than merging behind the worker's back.
#   3. The re-applied change then lands on the **new** version, and the server
#      holds exactly one more change record — not two, and not the stale one.
#
# The verdict is read out of Postgres, never off the screen. Every earlier phase
# that trusted a number on a handset was wrong about something (Phase 5's stale
# MyWork counts, twice).
#
# Usage:  bash tool/durability/tracker_row_delta.sh
# Env:    BACKEND=<path to sibling repo>  COMMUNITY=<settlement name>
#         DUR_PROJECT=<project name>      DEVICE=<adb serial>
set -euo pipefail
cd "$(dirname "$0")/../.."
source tool/durability/adb_lib.sh

BACKEND="${BACKEND:-$HOME/Desktop/projects/personal/smart_comm-r}"
COMMUNITY="${COMMUNITY:-Demo Settlement 1}"

require_device
disable_soft_keyboard
trap 'restore_soft_keyboard || true; airplane_off || true' EXIT

query_backend() {
  ( cd "$BACKEND" && docker compose -f docker-compose.dev.yml exec -T web \
      python manage.py shell -c "$1" ) 2>/dev/null | tr -d '\r'
}

# Scrolls looking for a needle, and returns 1 rather than dying when it is absent.
#
# It does **not** wrap `ui_reveal`, and that is the point. `ui_reveal` ends in
# `fail`, which `exit`s — and `ui_reveal ... || return 1` cannot catch an exit,
# because the exit takes the whole script with it. Redirecting stderr then hides
# the message, so the run simply stops mid-way with status 0 and no explanation.
# That cost a run here, exactly as the note in `tree_to_analysis.sh` warns; this is
# that script's version, which only uses helpers that return.
try_reveal() {
  local needle="$1" i
  if ui_dump && [ -n "$(ui_find "$needle")" ]; then return 0; fi
  for (( i=0; i<SCROLL_BUDGET; i++ )); do
    ui_scroll_up
    if ui_dump && [ -n "$(ui_find "$needle")" ]; then return 0; fi
  done
  for (( i=0; i<SCROLL_BUDGET; i++ )); do
    ui_scroll_down
    if ui_dump && [ -n "$(ui_find "$needle")" ]; then return 0; fi
  done
  return 1
}

# How far to scroll before giving up on a needle.
#
# Six was enough on a fresh emulator and not enough on a phone that had been
# through a dozen runs: each run appends a row, the newest sorts **last** (nothing
# pending on it), and one swipe covers about a third of a screen — so the budget
# has to clear the whole list, not one screenful. At 21 rows six swipes stopped
# short and the run reported "the appended row never reached the device" while the
# server log showed the device pulling normally. Same misreading as before, one
# layer out: not scrolled far enough is not absent.
SCROLL_BUDGET="${SCROLL_BUDGET:-14}"

# Reveals a row and taps it somewhere that is actually on screen.
#
# `try_reveal` returns the instant the needle appears in a dump, which is when it
# has *just* crossed the bottom edge — so its node centre can sit under the
# navigation bar and the tap lands on the system bar instead. The dump shows the
# row, the tap does nothing, and the run reports the next screen as missing. The
# adb_lib note about `ui_reveal` leaving its needle at the bottom edge says the
# same thing; this is that warning applied.
#
# One extra scroll when the row is in the bottom sixth, then tap from a fresh dump.
reveal_and_tap() {
  local needle="$1" coords y height
  try_reveal "$needle" || return 1
  height=$(_adb shell wm size | tr -d '\r' \
    | awk -F': ' '/Override size/{o=$2} /Physical size/{p=$2} END{print (o != "" ? o : p)}')
  height=${height#*x}
  ui_dump || return 1
  coords=$(ui_find "$needle") || return 1
  y=${coords#* }
  if [ "$y" -gt $((height * 5 / 6)) ]; then
    ui_scroll_down
    ui_dump || return 1
    coords=$(ui_find "$needle") || return 1
  fi
  [ -n "$coords" ] || return 1
  # shellcheck disable=SC2086
  _adb shell input tap $coords
  sleep 2
  return 0
}

# Taps 'Save update' and waits for the sheet to have actually closed, retrying the
# tap once.
#
# Observed flaky across runs: the same tap that worked one run left the sheet open
# the next, with the typed text still in the box. A modal bottom sheet is animating
# and carries a scrim, so a tap dispatched a few frames early lands on nothing —
# and asserting immediately afterwards reports "the app did not save" for what is
# really a missed tap. Poll for the *outcome* rather than sleeping a guessed amount.
# The MON-01 tile lives under Monitoring, below the fold on a 360 dp grid, so it
# has to be scrolled to every time — not only the first. Reaching for it with a
# bare tap works on the run where the grid happens to be scrolled already, which is
# the worst kind of green.
open_my_activities() {
  log "opening My Activities"
  ui_tap_any 'Capture' 'Tattara'
  sleep 1
  try_reveal 'My Activities' || fail "the MON-01 tile is not on the grid"
  sleep 1   # the reveal's scroll is still gliding when the dump is taken
  ui_tap_text 'My Activities'
  sleep 3
}

# Taps the sheet's Save button **above its centre**.
#
# `Save update` is the last widget in a scrolling bottom sheet, so its node centre
# can sit under the gesture navigation bar even though the dump reports it as
# on-screen. The tap then lands on the system bar and nothing happens — the button
# is right there in `ui_screen`, which is what makes it look like the app ignored
# the press. Nudging the tap up by a third of the button's height keeps it inside
# the widget and clear of the bar.
tap_save_button() {
  local coords x y
  ui_dump || return 1
  coords=$(ui_find 'Save update') || return 1
  [ -n "$coords" ] || return 1
  x=${coords% *}
  y=${coords#* }
  # shellcheck disable=SC2086
  _adb shell input tap $x $((y - 24))
  return 0
}

# Saves the sheet and confirms it **closed**, which is the reliable signal.
#
# The obvious check — look for "Waiting to send" on the card afterwards — is not
# reliable and cost several runs. The sheet closes onto a lazy list still scrolled
# wherever the previous reveal left it, rows accumulate across runs, and the chip is
# one node among thirty. The sheet's own disappearance is unambiguous and needs no
# scrolling, and the *substance* of the save is checked against Postgres at the end
# where it cannot be misread.
save_and_close() {
  local try
  for try in 1 2 3; do
    try_reveal 'Save update' || true
    sleep 1
    tap_save_button || true
    sleep 4
    ui_dump || true
    if [ -z "$(ui_find 'Save update')" ]; then
      log "saved (the sheet closed on attempt $try)"
      return 0
    fi
    log "the save did not take on attempt $try — retrying"
  done
  return 1
}

# --------------------------------------------------------------------------- #
# 0. A tracker row must exist server-side, with a finalized action plan behind
#    it (that is what seeds the rows). Created here so the run is repeatable on
#    a fresh instance rather than depending on somebody's leftover state.
# --------------------------------------------------------------------------- #
# A uniquely-named row is **appended**, never assumed to be `rows[0]`.
#
# The first cut created the tracker and took its first row, which works exactly
# once: a community that already has a tracker hands back somebody else's row at
# whatever version it had reached (v7, on the first real run), and the script then
# edits a row it did not seed and asserts arithmetic that was never true. Appending
# gives a row this run owns, at a version it read rather than guessed.
ACTIVITY="Durability delta $$"
log "appending a tracker row for '$COMMUNITY' — $ACTIVITY"
SEED=$(query_backend "
from projects.models import Community
from monitoring.services import ImplementationTrackerService
from django.contrib.auth import get_user_model
u = get_user_model().objects.filter(is_superuser=True).first()
c = Community.objects.filter(settlement_name='$COMMUNITY').first()
if not c:
    print('SEED_FAILED no such community'); raise SystemExit
res = ImplementationTrackerService.get(u, c.id)
if not res['success']:
    res = ImplementationTrackerService.create(u, c.id)
added = ImplementationTrackerService.add_row(u, c.id, {'activity': '$ACTIVITY', 'status': 'planned', 'responsible': 'Durability Runner'})
if not added['success']:
    print('SEED_FAILED', added.get('error_code'), added.get('message')); raise SystemExit
row = added['data']['row']
print('TRACKER', ImplementationTrackerService.get(u, c.id)['data']['id'])
print('ROW', row['row_id'])
print('VERSION', row['row_version'])
")
printf '%s\n' "$SEED" | grep -q '^TRACKER ' || fail "could not seed a tracker row: $SEED"
TRACKER=$(printf '%s\n' "$SEED" | awk '/^TRACKER /{print $2}')
ROW=$(printf '%s\n' "$SEED" | awk '/^ROW /{print $2}')
# The row's version is read, never assumed. A community that already had a tracker
# hands back an existing row at whatever version it reached, and hardcoding 1 here
# would make the whole run's arithmetic wrong in a way that looks like a defect.
BASE_VERSION=$(printf '%s\n' "$SEED" | awk '/^VERSION /{print $2}')
[ -n "$BASE_VERSION" ] || fail "could not read the row's version: $SEED"
WEB_VERSION=$((BASE_VERSION + 1))
FINAL_VERSION=$((BASE_VERSION + 2))
log "tracker=$TRACKER row=$ROW base_version=$BASE_VERSION"

# --------------------------------------------------------------------------- #
# 1. Pull it to the handset, then go offline and edit it.
# --------------------------------------------------------------------------- #
# Pull the new row down, and **confirm it arrived before going offline**.
#
# A fixed sleep after one swipe was enough on three runs out of four, and the run it
# was not enough on failed later, in a place that had nothing to do with syncing. A
# scenario whose setup is timing-dependent reports its flakiness as a defect in
# whatever it happens to touch next.
row_reached_device() {
  local attempt
  for attempt in 1 2 3; do
    force_stop
    launch
    unlock
    ui_tap_any 'My Work' 'Ayyukana'
    sleep 2
    _ui_swipe 30 70   # pull-to-refresh; the scroll stays in the top half so the
    sleep 12          # gesture is never read as glide typing over the IME
    open_my_activities
    # `try_reveal`, not `ui_wait`: the list is a lazy builder, so a row below the
    # fold is not in the dump at all and `ui_wait` reports it absent. Rows
    # accumulate across runs and the newest sorts last (nothing pending on it), so
    # the row this run just added is *exactly* the one that will be off-screen.
    # This cost four runs and looked like a sync failure the whole way.
    if try_reveal "$ACTIVITY"; then
      log "the row reached the device on attempt $attempt"
      return 0
    fi
    log "the row is not down yet (attempt $attempt)"
  done
  return 1
}
row_reached_device || fail "the appended row never reached the device"

airplane_on
force_stop
launch
unlock
open_my_activities
try_reveal "$ACTIVITY" || fail "the row vanished after going offline"

log "editing the row offline"
reveal_and_tap "$ACTIVITY" || fail "could not open the row's update sheet"
sleep 1
ui_tap_text 'Ongoing'
# The comments box is nameless in a dump (Flutter maps a label to hintText, which
# the XML has no column for), so it is addressed by ordinal — and it is **index 0**,
# because it is the sheet's only text input. The two date fields look like inputs on
# screen and are not: they are tappable containers that open a picker, so they do not
# appear as EditText at all. Counting what a screen *looks* like rather than what the
# dump reports is how the first run addressed a field that was not there.
ui_type_into 0 'Started with the ward head'
sleep 1
save_and_close || fail "the offline edit would not save"
# The queued delta is proven by Postgres at the end of the run; here we only need
# to know the worker's edit was accepted by the sheet.

# --------------------------------------------------------------------------- #
# 2. Someone else edits the same row on the web while the handset is offline.
#    This is what makes the next push stale — and it has to happen *before* the
#    device reconnects, or there is nothing to collide with.
# --------------------------------------------------------------------------- #
log "changing the same row server-side, as another user would"
query_backend "
from monitoring.services import ImplementationTrackerService
from projects.models import Community
from django.contrib.auth import get_user_model
u = get_user_model().objects.filter(is_superuser=True).first()
c = Community.objects.filter(settlement_name='$COMMUNITY').first()
r = ImplementationTrackerService.patch_row(u, c.id, '$ROW', $BASE_VERSION, {'status': 'completed', 'comments': 'closed it off'})
print('WEB_EDIT', 'done' if r['success'] else r.get('error_code'))
" | grep -q 'WEB_EDIT done' || fail "the server-side edit did not apply"

# --------------------------------------------------------------------------- #
# 3. Reconnect. The delta must be refused, and the handset must offer the
#    refreshed row rather than merging.
# --------------------------------------------------------------------------- #
airplane_off
sleep 4
log "reconnecting and letting the delta go"
# Relaunch *before* reaching for the bottom nav. My Activities is pushed above the
# shell, so while it is open there are no tabs on screen at all — the same trap as
# a full-screen capture route, and the reason every scenario here starts a new leg
# with force_stop/launch rather than assuming where it is.
force_stop
launch
unlock
ui_tap_any 'My Work' 'Ayyukana'
sleep 2
_ui_swipe 30 70
sleep 25
open_my_activities

# Revealed, not asserted, for the same lazy-list reason.
try_reveal "$ACTIVITY" || fail "the edited row is no longer in the list"
sleep 1
ui_assert_text 'Re-apply your change' \
  || fail "a stale delta did not surface as a re-apply — check the push log"

STALE=$(query_backend "
from monitoring.models import TrackerRowChange
from monitoring.services import ImplementationTrackerService
from projects.models import Community
from django.contrib.auth import get_user_model
u = get_user_model().objects.filter(is_superuser=True).first()
c = Community.objects.filter(settlement_name='$COMMUNITY').first()
row = next(r for r in ImplementationTrackerService.get(u, c.id)['data']['rows'] if r['row_id'] == '$ROW')
print('ROW_VERSION', row['row_version'])
print('ROW_STATUS', row['status'])
print('SYNC_SOURCED', TrackerRowChange.objects.filter(tracker_id='$TRACKER', row_id='$ROW', source='sync').count())
")
printf '%s\n' "$STALE" | grep -q "^ROW_VERSION $WEB_VERSION\$" \
  || fail "the stale delta was applied anyway — the row should still be at v$WEB_VERSION: $STALE"
printf '%s\n' "$STALE" | grep -q '^SYNC_SOURCED 0$' \
  || fail "a sync-sourced change exists already — the stale delta got through: $STALE"
log "the stale delta did NOT apply (row still at v$WEB_VERSION, no sync-sourced change)"

# --------------------------------------------------------------------------- #
# 4. Re-apply on the refreshed base. It must land on the new version.
# --------------------------------------------------------------------------- #
log "re-applying the change on the refreshed row"
reveal_and_tap "$ACTIVITY" || fail "could not reopen the row's update sheet"
sleep 1
ui_assert_text 'Someone else changed this row' \
  || fail "the sheet did not show what the other person did"
ui_tap_text 'Ongoing'
save_and_close || fail "the re-applied change would not save"
sleep 2
# Same again: leave the pushed route before looking for the tabs.
force_stop
launch
unlock
ui_tap_any 'My Work' 'Ayyukana'
sleep 2
_ui_swipe 30 70
sleep 25

RESULT=$(query_backend "
from monitoring.services import ImplementationTrackerService
from monitoring.models import TrackerRowChange
from projects.models import Community
from django.contrib.auth import get_user_model
u = get_user_model().objects.filter(is_superuser=True).first()
c = Community.objects.filter(settlement_name='$COMMUNITY').first()
data = ImplementationTrackerService.get(u, c.id)['data']
row = next(r for r in data['rows'] if r['row_id'] == '$ROW')
print('FINAL_STATUS', row['status'])
print('FINAL_VERSION', row['row_version'])
print('CHANGES', TrackerRowChange.objects.filter(tracker_id='$TRACKER', row_id='$ROW').count())
print('SYNC_SOURCED', TrackerRowChange.objects.filter(tracker_id='$TRACKER', row_id='$ROW', source='sync').count())
")
printf '%s\n' "$RESULT"
printf '%s\n' "$RESULT" | grep -q '^FINAL_STATUS ongoing$' \
  || fail "the re-applied change did not reach the row"
printf '%s\n' "$RESULT" | grep -q "^FINAL_VERSION $FINAL_VERSION\$" \
  || fail "the row is not at v$FINAL_VERSION — the delta did not apply on the refreshed base"
printf '%s\n' "$RESULT" | grep -q '^SYNC_SOURCED 1$' \
  || fail "expected exactly one sync-sourced change — a duplicate delta got through"

log "PASS — offline delta applied, stale delta refused and re-applied on the new base"
