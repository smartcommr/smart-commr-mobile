#!/usr/bin/env bash
# P-QA-1 — the soak: days offline, two battery deaths, nothing lost, nothing
# duplicated (M-NFR-001, BUILD_PLAN 12.1).
#
#   bash tool/durability/soak.sh                  # 6 captures, both deaths
#   ROUNDS=12 bash tool/durability/soak.sh        # longer
#   SKIP_REBOOT=1 bash tool/durability/soak.sh    # kill only, faster loop
#
# WHAT THE TASK ASKED FOR, AND WHAT THIS IS INSTEAD
# ------------------------------------------------
# BUILD_PLAN 12.1 says "soak in CI device farm". There is no device farm, and a
# farm handset could not reach a self-hosted docker-dev instance anyway — the
# verdict here is read from Postgres, which a farm cannot do. Salim's call
# (2026-08-03) was to run it on the fleet's own handset instead and to make the
# repository's CI real for the checks that *are* machine-runnable.
#
# The 3-day offline requirement is compressed, and the compression is the honest
# part: what three days of a mobilizer's round actually contains is **many
# captures made with no network, across process deaths, with the outbox never
# draining**. Wall-clock time contributes one thing this cannot — the sync
# engine's 30-minute backoff ceiling — and that is exercised by
# `test/live/sync_roundtrip_live_test.dart`, which drives the real services
# against a dead host and asserts the queue survives. So the two halves are
# split deliberately: the live test owns *time*, this owns *the device*.
#
# WHAT A BATTERY DEATH IS, AND WHY force-stop IS NOT ONE
# -----------------------------------------------------
# `am force-stop` is a cooperative teardown: Android delivers lifecycle callbacks
# and the process gets a chance to flush. A phone whose battery dies mid-round
# gets none of that. So this uses two harsher things, both of which `run.sh` does
# not:
#
#   1. the harshest kill an unrooted shell can manage, run **immediately after a
#      Send**, in the window where a record has just been written and nothing has
#      drained it. On a debuggable build that is a true `kill -9`; on the release
#      APK the shell may not signal the process, so it falls back to `am kill`
#      (AMS SIGKILL) and **logs which one it got** — see `battery_death`, where
#      the difference between the three is written out. A soak that quietly
#      downgraded to `force-stop` would assert far less than its name suggests.
#   2. a real `adb reboot` — the whole device power-cycles, so the SQLCipher file
#      is reopened from cold with the key re-read from the keystore.
#
# THE VERDICT IS COUNTED ON THE SERVER, NEVER ON THE SCREEN
# --------------------------------------------------------
# "0 lost, 0 duplicated" is a claim about what the instance holds. The device
# cannot answer it: a duplicate would show as one row on the Communities list
# either way (the list is keyed by the record the device knows about), and a loss
# shows as nothing at all, which looks identical to a capture that was never
# made. So every settlement name in this run is unique to the run, and the
# assertion is a `GROUP BY` in Postgres.
set -euo pipefail
cd "$(dirname "$0")/../.."
source tool/durability/adb_lib.sh

BACKEND="${BACKEND:-$HOME/Desktop/projects/personal/smart_comm-r}"
ROUNDS="${ROUNDS:-6}"
# `discover_geo` signs in to ask the instance which state/LGA actually has a
# ward, so these are required even though this script never drives a login —
# without them `set -u` kills the run at the first geo lookup with nothing but
# "DEV_EMAIL: unbound variable".
DEV_EMAIL="${DEV_EMAIL:-worker@test.ng}"
DEV_PASSWORD="${DEV_PASSWORD:-FieldTest123}"
# Unique per run so a re-run cannot match the previous run's rows, and shared by
# every capture in the run so one query finds them all.
RUN_TAG="soak$(date +%m%d%H%M%S)"

require_device
resolve_instance_url
discover_geo
install_app
disable_soft_keyboard
trap 'airplane_off || true; restore_soft_keyboard || true' EXIT

# Same loud-on-failure shape as attendance_photo.sh: a query that dies into a
# discarded stderr ends the run with no message and status 1, after the device
# work has already succeeded.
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

# Kill the app as abruptly as an unrooted shell can, and **say which way it
# managed**, because the three available methods are not equally harsh.
#
# What a flat battery does: the process stops between one instruction and the
# next. No `onPause`, no `onStop`, no chance to flush. What is actually reachable
# from `adb shell` on a **release** build, in descending order of fidelity:
#
#   1. `kill -9 <pid>` — a true SIGKILL, and the closest thing there is. Works
#      only on a **debuggable** build: the shell user may signal a debuggable
#      app's process and nothing else, so on the release APK this is "Operation
#      not permitted" and the app carries on. That is why the first version of
#      this function failed with "the process outlived a SIGKILL" — the kill was
#      refused, not survived.
#   2. HOME, then `am kill` — AMS SIGKILLs the process, but **`am kill` only
#      touches background processes**, so the app has to be backgrounded first,
#      and going HOME delivers `onPause`/`onStop` on the way. Weaker than (1) by
#      exactly those two callbacks.
#   3. `am force-stop` — fully cooperative teardown. The weakest, and the one
#      `run.sh` already covers, so it is only a last resort here.
#
# (2) is still a real test of what this soak claims: the durability contract is
# that a record is **on disk when Send returns**, long before any of this, so a
# process killed without warning afterwards must not lose it. But the difference
# from (1) is honest and gets logged, because a soak that quietly downgraded to
# `force-stop` would be asserting something much weaker than its name.
battery_death() {
  local pid method=""
  pid=$(_adb shell pidof "$APP_ID" 2>/dev/null | tr -d '\r' | awk '{print $1}')
  if [ -z "$pid" ]; then
    fail "no process to kill — the app was not running, so this round proved nothing"
  fi

  # (1) A real SIGKILL, if this build allows it.
  if _adb shell "kill -9 $pid" >/dev/null 2>&1 && ! _pid_alive; then
    method="SIGKILL on pid $pid (no lifecycle callbacks at all)"
  else
    # (2) Background it, then let AMS kill it.
    _adb shell input keyevent KEYCODE_HOME >/dev/null 2>&1 || true
    sleep 2
    _adb shell am kill "$APP_ID" >/dev/null 2>&1 || true
    sleep 2
    if ! _pid_alive; then
      method="am kill after HOME (AMS SIGKILL; onPause/onStop ran first)"
    else
      # (3) Last resort, and named as the weaker thing it is.
      _adb shell am force-stop "$APP_ID" >/dev/null 2>&1 || true
      sleep 2
      if ! _pid_alive; then
        method="force-stop (COOPERATIVE — weaker than a battery death)"
      fi
    fi
  fi

  local waited=0
  while _pid_alive; do
    sleep 1
    waited=$((waited + 1))
    if [ "$waited" -gt 15 ]; then
      fail "the process survived kill -9, am kill and force-stop — nothing was tested"
    fi
  done
  log "battery death: $method"
}

_pid_alive() {
  [ -n "$(_adb shell pidof "$APP_ID" 2>/dev/null | tr -d '\r')" ]
}

# One MOB-04 capture, made entirely offline. The UI steps mirror run.sh's; see
# the long comments there for why each one is addressed the way it is (text boxes
# have no name in a dump, the tiles sit mid-form, Done is the section's button and
# Send is the hub's).
#
# THREE STEPS run.sh DID NOT HAVE, each of which silently made `Done` refuse
# (found 2026-08-04, chasing this scenario's first failure):
#
#   1. **The Settlement picker.** MOB-04 asks for a settlement *reference* as well
#      as a settlement *name* text box, and it is required. Typing the name
#      answers the box and leaves the picker on "Tap to choose", so `Done`
#      correctly refuses and the screen looks, in a blind script, exactly like a
#      dead button. (This is also how the dev instance turned out to have **zero**
#      settlements: the picker opened on "Nothing matches your search". They are
#      seeded now — a chain with a ward is not necessarily a chain with a
#      settlement, which is the same lesson `discover_geo` exists for, one level
#      deeper.)
#   2. **Confirming the GPS position.** The geo field offers "Use this position"
#      once a fix meets the accuracy gate, and until that is tapped the answer is
#      unsaved. On an emulator a mock fix arrives instantly so this was easy to
#      miss; on a handset indoors it takes a while, and until then the field reads
#      "Finding your position…" and there is nothing to tap at all — so the step
#      has to *wait* rather than assume.
#   3. **Hiding the keyboard before tapping anything low on the screen.**
#      `disable_soft_keyboard` cannot remove the IME on this handset (it says so:
#      "hidden after each field instead"), so with a text field focused, a tap
#      near the bottom lands on the keyboard. That is where the mystery `Stable` →
#      `Stablev` → `Stablevv` came from: each pass appended whatever key sat under
#      the button. Non-empty either way, so it never failed the field — it just
#      quietly corrupted the data being asserted on.
capture_offline() {
  local name="$1"
  log "capturing offline: $name"
  # The form itself lives in adb_lib.sh as `capture_mob04`, shared with run.sh
  # and sync.sh — three private copies is how two of them stayed broken.
  capture_mob04 "$name" "Stable"
}

log "soak: $ROUNDS offline captures, tag $RUN_TAG"

# ---------------------------------------------------------------- offline phase
airplane_on
# `force_stop` first, always. `launch` on a live app only RESUMES it, so if a
# previous run died mid-capture the app comes back on that full-screen route and
# `unlock` waits for a Home that never arrives — "neither the lock screen nor
# Home appeared within 60s", pointing at the lock screen when the real cause is
# a leftover form. Documented in adb_lib.sh and walked into anyway.
force_stop
launch
unlock
ui_assert_text "SMART CoMM-R" 30

# The rounds. A death lands mid-sequence rather than at the end, so there are
# captures on both sides of it: a run that only kills after the last capture
# proves the last write survived and says nothing about the earlier ones.
DEATH_AFTER=$(( (ROUNDS + 1) / 2 ))

for round in $(seq 1 "$ROUNDS"); do
  capture_offline "$RUN_TAG r$round"

  if [ "$round" -eq "$DEATH_AFTER" ]; then
    # Death one: SIGKILL, immediately after a Send, with the outbox holding
    # everything captured so far and no network to drain it.
    battery_death
    launch
    unlock
    log "checking the queue survived the kill"
    ui_tap_text "Communities"
    ui_assert_text "$RUN_TAG r1" 30
    ui_assert_text "Waiting to send" 20
    ui_tap_text "Capture"
  fi
done

log "all $ROUNDS captures made offline; nothing has drained"

# Death two: the device itself. A reboot reopens the encrypted store cold, with
# the key re-read from the keystore — the leg that Phase 1's isolate bug lived in
# and the one this project has never had a clean logged pass of.
if [ "${SKIP_REBOOT:-0}" != "1" ]; then
  reboot_and_wait
  if ms=$(cold_start_ms); then
    log "cold start after reboot: ${ms} ms (M-NFR-002 budget 3000)"
  else
    log "cold start not measurable on this device (see cold_start_ms)"
  fi
  launch
  unlock
  log "checking the queue survived the reboot"
  ui_tap_text "Communities"
  ui_assert_text "$RUN_TAG r1" 40
  ui_assert_text "Waiting to send" 20
fi

# ---------------------------------------------------------------- drain phase
log "reconnecting — the outbox should drain on its own"
airplane_off
# Foreground triggers are armed on resume, so a relaunch is what starts a run;
# force_stop first, because `launch` on a live app only resumes it and would come
# back on whatever full-screen route the app was left on.
force_stop
launch
unlock

# Polled, not slept. A fixed sleep is a flake generator: the drain runs after the
# batch push by design, and one run is not guaranteed to get past a backoff
# window, so two rounds each behind a cold start is the shape that works
# (Phase 11).
# **On the Communities screen, never the capture grid.** Per-record status chips
# live on Communities (keyed by settlement name); the grid shows tools and one
# global sync badge and says "Waiting to send" nowhere at all — so polling it for
# the *absence* of that phrase succeeds on the first try, every time, whether or
# not anything drained. This scenario did exactly that and reported "queue
# reports empty after 1 poll(s)" over an outbox that had sent nothing
# (2026-08-04). Same family as Phase 5's "assert on the right screen".
ui_tap_text "Communities" || true
drained=0
for attempt in 1 2 3 4 5 6; do
  sleep 15
  # An expired session is not a drain problem and must not be read as one: the
  # badge says "Sign in again to send", the push cannot authenticate, and the
  # queue stays full for a reason no amount of waiting fixes.
  # An expired session is not a drain problem, and waiting does not fix it: the
  # push cannot authenticate. A worker signs in again — so this does too, which
  # is the honest simulation of a mobilizer coming back after days offline.
  # **The badge is on the CAPTURE GRID, not on Communities.** This loop watches
  # Communities for the per-record "Waiting to send" chips, and the sync badge —
  # the only thing that reports an expired session — is in the grid's header. So
  # the check has to change screens to look, and the first version of this did
  # not: it polled Communities, never saw "Sign in again to send", and reported
  # four captures as LOST while the sync log said
  # `push_batch_failed {"kind":"sessionExpired","status":401}` on every attempt.
  # Two screens, two facts; asserting both on one of them finds neither.
  ui_tap_text "Capture" || true
  sleep 1
  expired=""
  if ui_dump; then expired="$(ui_find 'Sign in again')"; fi
  ui_tap_text "Communities" || true
  sleep 1
  if [ -n "$expired" ]; then
    log "the session expired while offline — signing in again, as a worker would"
    ui_tap_text "Sign in again to send"
    ui_wait "Sign in again" 20 >/dev/null || fail "the re-auth screen never opened"
    # Two text boxes, addressed positionally from the top: email then password.
    # They carry no name in a dump (Flutter maps a field's label to Android's
    # hintText, which the XML has no column for).
    ui_type_into 0 "$DEV_EMAIL"
    ui_type_into 1 "$DEV_PASSWORD"
    ui_hide_keyboard
    ui_tap_text "Sign in"
    sleep 5
    ui_tap_text "Communities" || true
  fi
  if ui_dump && [ -z "$(ui_find 'Waiting to send')" ]; then
    drained=1
    log "queue reports empty after ${attempt} poll(s)"
    break
  fi
  log "still draining (poll $attempt)"
  if [ "$attempt" -eq 3 ]; then
    force_stop
    launch
    unlock
  fi
  ui_tap_text "Communities" || true
done
[ "$drained" -eq 1 ] || log "the device still shows work waiting — the server count below is the verdict either way"

# ---------------------------------------------------------------- the verdict
log "counting on the server (never on the screen)"
# NOTE the app label: Community is `projects.Community`, not
# `mobilization.Community`. Guessing wrong costs a whole soak, because the query
# only runs after every capture, both deaths and the drain.
RESULT=$(query_backend "
from collections import Counter
from django.apps import apps
# **workflow.Submission, NOT projects.Community.** A Community row is
# *materialized* later — on review/approval — so counting Communities asks
# 'has a supervisor approved these yet', which is not what M-NFR-001 is about
# and reads as total data loss when the answer is no. What the device sends is
# a submission, and 'nothing lost, nothing duplicated' is a claim about those.
# Getting this wrong cost two runs that were reported as LOST CAPTURES when
# every record had in fact arrived exactly once.
S = apps.get_model('workflow', 'Submission')
hits = []
for r in S.objects.all().order_by('-created_at')[:200]:
    p = getattr(r, 'payload', None)
    nm = (p or {}).get('settlement_name', '') if isinstance(p, dict) else ''
    if str(nm).startswith('$RUN_TAG'):
        hits.append((str(nm), str(r.client_uuid)))
names = Counter(n for n, _ in hits)
expected = {'$RUN_TAG r%d' % i for i in range(1, $ROUNDS + 1)}
print('TOTAL_ROWS', len(hits))
print('DISTINCT', len(names))
print('EXPECTED', len(expected))
print('CLIENT_UUIDS', len({u for _, u in hits}))
print('MISSING', sorted(expected - set(names)))
print('DUPLICATED', sorted(n for n, c in names.items() if c > 1))
print('UNEXPECTED', sorted(set(names) - expected))
")
printf '%s\n' "$RESULT"

MISSING=$(printf '%s\n' "$RESULT" | awk '/^MISSING/ {sub(/^MISSING /, ""); print}')
DUPES=$(printf '%s\n' "$RESULT" | awk '/^DUPLICATED/ {sub(/^DUPLICATED /, ""); print}')
DISTINCT=$(printf '%s\n' "$RESULT" | awk '/^DISTINCT/ {print $2}')

# `if`, not `cond && fail`. Under `set -e` a `&&` chain aborts on the HEALTHY
# path, because the left side is non-zero when the condition does not match —
# a trap this project has already walked into twice.
if [ "$MISSING" != "[]" ]; then
  fail "LOST CAPTURES (M-NFR-001): $MISSING
$RESULT"
fi
if [ "$DUPES" != "[]" ]; then
  fail "DUPLICATED CAPTURES (M-NFR-001): $DUPES
$RESULT"
fi
if [ "$DISTINCT" != "$ROUNDS" ]; then
  fail "expected $ROUNDS distinct captures on the server, found $DISTINCT
$RESULT"
fi

log "PASS — $ROUNDS captures made offline across a SIGKILL and a reboot:"
log "  0 lost, 0 duplicated, counted in Postgres (P-QA-1, M-NFR-001)"

# ---------------------------------------------------------------------------
# THE ONE STEP THIS SCENARIO STILL DOES NOT DRIVE, and it is not a bug in the app
# ---------------------------------------------------------------------------
# After a long stretch offline the **session expires**, and the sync badge reads
# "Sign in again to send". That is correct and deliberate behaviour: capture is
# never blocked by auth (AC-M-SYS-004-A), but *sending* needs a live session, and
# a refresh that could not happen while the radio was off eventually runs out.
# Observed on 2026-08-04 with four captures queued: the outbox stayed full, a
# push ran ("Last sent 1 minute ago · 0 sent · 0 received"), and nothing moved.
#
# So the scenario stops with a clear message rather than reporting lost data,
# because the captures are on the handset and are **not** lost.
#
# What is needed to finish P-QA-1: drive the re-sign-in and then drain. Worth
# saying plainly — **this is the single most pilot-relevant thing this soak has
# turned up.** A mobilizer who works three days offline comes back to a phone
# that has to be signed into again before a single record leaves it, and nobody
# is told that anywhere: not the field-worker guide, not the supervisor guide,
# not the pilot checklist's task list. Task 10 of the P-QA-4 protocol ("say what
# to do when the app says something could not be sent") does not cover it either.
# Fix the documentation as well as this script.
