#!/usr/bin/env bash
# Phase 11.1 — MON-04's camera path, end to end on real hardware (M-SYS-031,
# M-MON04-030, FR-M-042, contract §7.7).
#
# **Phase 9 built this path and could not verify it.** Its own note said so: "no
# emulator can exercise MON-04's paper path honestly". An emulator's camera is a
# synthetic scene behind a stub intent; what it cannot tell you is whether a real
# OEM camera app hands bytes back in a form `image_picker` can read, which is the
# only part of the chain that is not this app's own code.
#
# The chain, and the one claim per link that would hurt in the field:
#
#   1. The intent opens the handset's **real** camera app. (A Transsion build on
#      an Infinix/Tecno is what the fleet actually runs.)
#   2. A photograph taken there comes back as bytes, resized to the 2000 px cap.
#   3. `MediaVault` writes it **app-private and encrypted**, named by the sha256
#      of the plaintext.
#   4. A sync run drains it through four non-idempotent calls and parks it.
#   5. **The digest the device recorded is the digest the server stored** — i.e.
#      the bytes the camera produced are the bytes that arrived, not a re-encode
#      or a truncation somewhere in the middle.
#   6. The worker's screen ends up saying so.
#
# It also walks the **cancel** path, because a worker who opens the camera and
# changes their mind must not be left with a stuck button or a phantom row — and
# `_busy` guarding the primary action is exactly the shape that strands a screen.
#
# The verdict is read from Postgres and from the app-private directory, never off
# the screen alone. Every phase of this project that trusted an on-screen number
# was wrong about something.
#
# Usage:  bash tool/durability/attendance_photo.sh
# Env:    BACKEND=<path to sibling repo>   DEVICE=<adb serial>
#         CLEAN=0 skips provisioning (for iterating on this script)
#         SKIP_INSTALL=1 reuses the installed APK — safe only when the resolved
#         instance URL has not changed, since it is a compile-time preset
#
# **Point the lens at something with detail.** The dedup in `queueSheet` is by
# content, so two runs that photograph an identical frame (a covered lens giving
# two identical black JPEGs) are correctly treated as one sheet — the script
# detects that and says so rather than failing obscurely.
set -euo pipefail
cd "$(dirname "$0")/../.."
source tool/durability/adb_lib.sh

BACKEND="${BACKEND:-$HOME/Desktop/projects/personal/smart_comm-r}"
# Unique per run, so the server assertion cannot match a previous run's sheet.
TITLE="P11 sheet $(date +%H%M%S)"

require_device
disable_soft_keyboard
trap 'restore_soft_keyboard || true' EXIT

# Runs Python in the web container and prints its stdout.
#
# **Loud on failure, unlike the `2>/dev/null` version the other scenarios use.**
# A one-word mistake in the query (`row.source_image`, which is a bare UUID column
# and not a Django FK) raised `AttributeError` into a discarded stderr, so
# `PARKED=$(query_backend …)` failed, `set -e` exited, and the run ended at the
# previous log line with **no message and status 1** — after the photograph had
# already worked. A harness that hides the one line explaining itself costs more
# than the bug it hides.
query_backend() {
  local out
  if ! out=$( ( cd "$BACKEND" && docker compose -f docker-compose.dev.yml exec -T web \
        python manage.py shell -c "$1" ) 2>&1 ); then
    fail "the backend query failed — is docker-dev up?
$out"
  fi
  if printf '%s\n' "$out" | grep -q '^Traceback'; then
    fail "the backend query raised:
$out"
  fi
  printf '%s\n' "$out" | tr -d '\r'
}

# The app's own encrypted media directory. Filenames ARE plaintext sha256s, which
# is what makes a device-vs-server digest comparison possible at all.
#
# Needs a debuggable build, and **`install_app` now produces a release one by
# default** (changed 2026-08-04, BUILD_PLAN 12.2 — every scenario had been
# verifying an artifact nobody installs, and the release build turned out not to
# start at all). Against a release APK `run-as` refuses, so the digest leg is
# skipped with a line saying so rather than silently asserting nothing.
#
# **Run this scenario with `DEBUG_APK=1` when the digest leg is the point.** It is
# the assertion that matters here — everything else can pass while the bytes
# change — so a release-mode run of this script proves strictly less than it looks
# like it does:
#
#     DEBUG_APK=1 bash tool/durability/attendance_photo.sh
#
# The honest reading of the two modes: release proves the *flow* works on the
# shipping artifact, debug proves the *bytes* are intact. Both are worth having,
# and neither substitutes for the other.
vault_digests() {
  _adb shell run-as "$APP_ID" ls /data/data/"$APP_ID"/files/media 2>/dev/null \
    | tr -d '\r' | sed -n 's/\.bin$//p' | sort
}

# Whether `run-as` will talk to us at all.
#
# Probed separately from `vault_digests`, because "the vault is empty" and
# "run-as refused" both look like no output — and they mean opposite things. On a
# fresh provision the vault genuinely IS empty, so without this the script cannot
# tell a correct empty from a build it cannot inspect, and would quietly skip its
# strongest assertion either way.
vault_readable() {
  _adb shell run-as "$APP_ID" ls /data/data/"$APP_ID" >/dev/null 2>&1
}

# The camera, awake and dumpable.
#
# Two OEM behaviours this has to survive, both found on an Infinix X6837:
#
#  * The Transsion camera drops into **power saving** after a few idle seconds —
#    a black screen reading "Double click on the screen to wake up" — and a
#    power-saving window has **no node tree at all**, so `uiautomator` answers
#    "null root node". Awake, the very same app dumps fine and every control
#    carries a resource-id. So the fix is to wake it, not to fall back to fixed
#    coordinates.
#  * `ui_dump` used to hand back the *previous* dump in that case (the device-side
#    file survived a failed dump), which read as "the camera never opened".
#    `ui_dump` deletes it first now; this function trusts its exit status.
wake_camera() {
  local i
  for (( i=0; i<4; i++ )); do
    if ui_dump && [ -n "$(ui_find --rid shutter_button)" ]; then return 0; fi
    log "  camera not dumpable (power saving?) — double-tapping to wake it"
    _adb shell input tap 540 1100 >/dev/null 2>&1 || true
    _adb shell input tap 540 1100 >/dev/null 2>&1 || true
    sleep 3
  done
  return 1
}

# True when a camera app has the screen.
#
# The grep runs **on the device** and the result is compared as a string, for the
# reason `app_has_focus` spells out and this function originally ignored: piping
# `dumpsys window` into a local `grep -q` makes grep close the pipe on its first
# match, `dumpsys` takes SIGPIPE, and under `set -o pipefail` the pipeline reports
# **failure on a successful match**. So this returned false with the Transsion
# camera plainly focused, and the run aborted saying the intent had not opened —
# blaming the app for the harness's bug, which is the worst kind of red.
camera_has_focus() {
  local focus
  focus=$(_adb shell "dumpsys window | grep mCurrentFocus" 2>/dev/null \
    | tr -d '\r' | tr '\n' ' ')
  case "$focus" in *camera*|*Camera*) return 0 ;; *) return 1 ;; esac
}

# Walks from Home to the paper-path screen, giving the session a name on the way.
#
# The paper path deliberately refuses without an activity title (the server's one
# required field), so the title is not optional set-up — it is the gate.
open_paper_path() {
  ui_tap_text "Monitoring"; sleep 1.5
  ui_tap_text "Attendance";  sleep 3
  ui_tap_text "Session";     sleep 2.5
  # EditText 0 is `activity_title`: the document's session section runs
  # community (a picker, not an input) → activity title → activity location, and
  # a field's label is not addressable because Flutter merges it into the field's
  # own node. Position from a known end is the documented way (adb_lib notes).
  ui_type_into 0 "$TITLE"
  ui_hide_keyboard
  sleep 1
  ui_tap_text "Signed on paper instead?"; sleep 3
  ui_assert_text "Paper attendance sheet"
}

# Home, from wherever the app currently is, with a sync run on the way.
#
# `force_stop` FIRST, deliberately. `launch` on a live app only resumes the
# existing task, so the app comes back on whatever full-screen route it was on —
# and `unlock` then waits for a lock screen or Home that will never arrive. A
# cold start is also what arms the foreground sync trigger, so this doubles as
# "make a sync run happen".
relaunch_to_home() {
  force_stop
  launch
  unlock
}

log "=== 1. a photograph, taken on the handset's own camera ==="
# Provisioning owns the install, because the instance URL is a **compile-time**
# preset: rebuilding without it hands the device a binary whose ServerConfig
# falls back to a SharedPreferences value a preset build never wrote, and the app
# comes back up unprovisioned with its data intact but unreachable. A fresh
# provision also empties the vault, which is what makes the before/after digest
# comparison below unambiguous.
if [ "${CLEAN:-1}" = "1" ]; then
  log "provisioning first (CLEAN=0 to skip)"
  SKIP_INSTALL="${SKIP_INSTALL:-0}" DEVICE="$DEVICE" \
    bash tool/durability/provision.sh >/dev/null \
    || fail "provisioning failed — run it on its own to see why:
         DEVICE=$DEVICE bash tool/durability/provision.sh"
  log "  provisioned"
fi

relaunch_to_home
open_paper_path

if vault_readable; then
  VAULT_READABLE=1
else
  VAULT_READABLE=0
  log "  run-as refused — a release build. The digest assertion will be skipped."
fi
BEFORE_DIGESTS=$(vault_digests || true)
BEFORE_COUNT=$(printf '%s' "$BEFORE_DIGESTS" | grep -c . || true)
log "  vault holds $BEFORE_COUNT file(s) before this run"

log "opening the camera"
ui_tap_text "Photograph the sheet"
sleep 5
camera_has_focus || fail "the photo intent did not open a camera app"
log "  the OEM camera has focus"

wake_camera || fail "the camera never became dumpable — cannot find its shutter"

SHUTTER=$(ui_find --rid shutter_button)
[ -n "$SHUTTER" ] || fail "no shutter_button on the camera screen"
log "  shutter at $SHUTTER"
# shellcheck disable=SC2086
_adb shell input tap $SHUTTER
sleep 4

# Transsion shows a confirm screen after the shutter: `done_button` accepts and
# hands the bytes back, `intent_action_cancel` is a RETAKE (it returns to the
# preview, it does not cancel the intent — BACK does that).
ui_dump || fail "could not read the camera's confirm screen"
DONE=$(ui_find --rid done_button)
[ -n "$DONE" ] || fail "no done_button after the shutter — did the capture fail?"
# shellcheck disable=SC2086
_adb shell input tap $DONE
log "  photograph accepted"
sleep 6

app_has_focus || fail "the app did not come back after the camera"
ui_dump || fail "could not read the screen after the camera returned"
ui_assert_text "Paper attendance sheet"

AFTER_DIGESTS=$(vault_digests || true)
NEW_DIGEST=$(comm -13 <(printf '%s\n' "$BEFORE_DIGESTS") <(printf '%s\n' "$AFTER_DIGESTS") | sed -n '/./p' | head -1)

if [ "$VAULT_READABLE" = "1" ] && [ -z "$NEW_DIGEST" ]; then
  if [ -n "$BEFORE_DIGESTS" ]; then
    # Correct behaviour, wrong conditions for this run: identical bytes are one
    # sheet by design. Say which it is instead of asserting past it.
    fail "no new file in the vault — the photograph was byte-identical to one already held (point the lens at something with detail and re-run)"
  fi
  fail "the photograph reached the app but nothing was written to the vault"
fi
if [ -n "$NEW_DIGEST" ]; then
  log "  new encrypted file, sha256=$NEW_DIGEST"
fi

log "=== 2. the cancel path leaves the screen usable ==="
ui_tap_text "Photograph the sheet"
sleep 5
camera_has_focus || fail "the camera did not reopen for the cancel leg"
_adb shell input keyevent 4 >/dev/null 2>&1
sleep 5
app_has_focus || fail "BACK from the camera did not return to the app"
ui_dump || fail "could not read the screen after cancelling"
CANCEL_DIGESTS=$(vault_digests || true)
if [ "$CANCEL_DIGESTS" != "$AFTER_DIGESTS" ]; then
  fail "cancelling the camera still wrote a file — a phantom sheet"
fi
# The primary action must not be left disabled by the `_busy` guard.
BTN=$(ui_find "Photograph the sheet")
[ -n "$BTN" ] || fail "the photograph button vanished after a cancel"
log "  no phantom row, button still live"

log "=== 3. a sync run parks it, and the digest survives the trip ==="

# Polled, not slept.
#
# A fixed wait here is a flake generator and this project has been bitten by the
# same shape twice (Phase 9's `ui_wait` against a lazy list, Phase 10's viewport
# read as an absence). The drain runs **after** the batch push — deliberately, so
# a slow upload can never hold the form outbox behind it — so the time to a parked
# sheet is the whole sync run plus four round trips, over whatever link the
# handset has. A 20-second sleep failed this assertion on a path that had already
# been proven to work by hand, which is worse than useless: it reads as a
# regression.
#
# Two rounds, each preceded by a cold start, because one sync run is not
# guaranteed to drain (a backoff window from an earlier failure is enough to skip
# it) and the engine's own periodic trigger is not something to bet a run on.
extract_row() {
  query_backend "
from monitoring.models import AttendanceExtract
from media_svc.models import MediaObject
row = AttendanceExtract.objects.filter(activity_title='$TITLE').order_by('-created_at').first()
if row is None:
    print('EXTRACT None')
else:
    img = MediaObject.objects.filter(id=row.source_image_id).first()
    print('EXTRACT', row.id)
    print('STATE', row.state)
    print('IMAGE', getattr(img, 'id', None))
    print('SHA256', getattr(img, 'sha256', None))
    print('UPLOADED', getattr(img, 'uploaded', None))
    print('SIZE', getattr(img, 'size', None))
    print('DIMENSIONS', getattr(img, 'width', None), 'x', getattr(img, 'height', None))
"
}

PARKED=""
for round in 1 2; do
  relaunch_to_home
  log "  cold start $round fired a sync run; polling the server for the drain"
  for (( i=0; i<9; i++ )); do
    sleep 10
    PARKED=$(extract_row)
    if ! printf '%s\n' "$PARKED" | grep -q "^EXTRACT None$"; then
      log "  arrived after ~$(( (i + 1) * 10 ))s on round $round"
      break 2
    fi
  done
  log "  not there yet after 90s"
done

# `source_image_id` is a bare UUID column, NOT a Django FK — there is no
# `row.source_image` to follow, and asking for one raises `AttributeError`, which
# `set -e` turns into a silent exit because `query_backend` swallows stderr. So
# the media object is fetched on its own id.
PARKED=$(query_backend "
from monitoring.models import AttendanceExtract
from media_svc.models import MediaObject
row = AttendanceExtract.objects.filter(activity_title='$TITLE').order_by('-created_at').first()
if row is None:
    print('EXTRACT None')
else:
    img = MediaObject.objects.filter(id=row.source_image_id).first()
    print('EXTRACT', row.id)
    print('STATE', row.state)
    print('IMAGE', getattr(img, 'id', None))
    print('SHA256', getattr(img, 'sha256', None))
    print('UPLOADED', getattr(img, 'uploaded', None))
    print('SIZE', getattr(img, 'size', None))
    print('DIMENSIONS', getattr(img, 'width', None), 'x', getattr(img, 'height', None))
")
printf '%s\n' "$PARKED"

# `if` rather than `cond && fail`. Under `set -e` a `grep -q … && fail` list
# exits non-zero on the **healthy** path (grep found nothing to complain about),
# and that aborts the script exactly when everything is fine.
if printf '%s\n' "$PARKED" | grep -q "^EXTRACT None$"; then
  # Deliberately does NOT call `open_paper_path` to gather more detail, tempting
  # as that is: it ends in `ui_assert_text`, which ends in `fail`, which `exit`s —
  # and `|| true` cannot catch an exit, so a diagnostic that failed would take the
  # message it was gathering down with it. That trap has cost this project a run
  # before (see `try_reveal` in tracker_row_delta.sh).
  ui_screen || true
  fail "the server holds no sheet titled '$TITLE' after two sync runs.
         Next step is on the handset, not in the server log: open Attendance →
         Session → 'Signed on paper instead?' and read the row. 'Waiting to send'
         is a slow link or a backoff window; 'This could not be sent' is a real
         failure and its reason is behind the row's info button."
fi
if ! printf '%s\n' "$PARKED" | grep -q "^UPLOADED True$"; then
  fail "the media object never finished uploading"
fi

SERVER_SHA=$(printf '%s\n' "$PARKED" | sed -n 's/^SHA256 //p' | head -1)
if [ -n "$NEW_DIGEST" ]; then
  # THE assertion of this scenario. Everything else could pass while the bytes
  # quietly changed on the way.
  [ "$SERVER_SHA" = "$NEW_DIGEST" ] \
    || fail "digest mismatch — device recorded $NEW_DIGEST, server stored $SERVER_SHA"
  log "  device digest == server digest ($SERVER_SHA)"
else
  log "  digest comparison skipped (no readable vault — release build?)"
fi

# `size` is deliberately NOT compared with the device's byte count. The server
# re-encodes an image after upload (`media_svc.process_image` EXIF-strips and
# writes the object back), which changes `size` and leaves `sha256` describing
# what the handset *sent* rather than what is stored. See docs/BACKEND_SCORING_FIXES.md.

log "=== 4. and the worker's screen says so ==="
open_paper_path
if ui_wait "Handed in" 30 >/dev/null; then
  log "  the sheet reads 'Handed in'"
else
  ui_screen || true
  fail "the sheet never reported itself handed in on the device"
fi

log "PASS — the camera path works on this handset, and the bytes survived it"
log "       title=$TITLE  digest=${NEW_DIGEST:-unread}"
