#!/usr/bin/env bash
# The Phase 5 Definition of Done, on real hardware (BUILD_PLAN 5, FR-M-020).
#
#   capture n records with no signal → n process deaths along the way →
#   reconnect → the server holds exactly n, and the device says so.
#
#   bash tool/durability/sync.sh                    # n = 3
#   N=5 bash tool/durability/sync.sh
#   DEVICE=emulator-5554 bash tool/durability/sync.sh
#
# Requires a provisioned device — `bash tool/durability/provision.sh` first.
#
# ## How this differs from run.sh
#
# `run.sh` is AC-M-SYS-020-A (Phase 4.6): a capture made offline is still
# *queued* after a force-kill and a reboot. It deliberately never reconnects,
# because durability is its whole claim.
#
# This is the other half, and the one Phase 5 exists for: the queue actually
# drains when signal returns, exactly once, without anyone tapping anything.
# The reconnect trigger has to fire on its own — a worker walking back into
# coverage does not know to pull-to-refresh, and a sync engine that needs them
# to has failed at the only job it has.
#
# ## Why the server is asked, not the screen
#
# "The device says Sent" and "the server has it" are different claims, and only
# the second one matters to a programme officer. Worse, the interesting bug —
# a retry that ingests twice — is invisible on the handset by construction:
# the device shows one row either way. So the assertion that closes this
# scenario counts rows **on the server**, by name, and requires exactly one
# each.

set -euo pipefail
cd "$(dirname "$0")/../.."
source tool/durability/adb_lib.sh

N="${N:-3}"
STAMP="P5-$(date +%H%M%S)"
DEV_EMAIL="${DEV_EMAIL:-worker@test.ng}"
DEV_PASSWORD="${DEV_PASSWORD:-FieldTest123}"

require_device
resolve_instance_url
discover_geo

# The names this run will create. Stamped with the clock so a re-run never
# collides with the last one's rows — and so the server-side count below can
# be scoped to *this* run rather than to whatever the instance already held.
names=()
for (( i=1; i<=N; i++ )); do names+=("$STAMP-$i"); done

# ---------------------------------------------------------------- offline --

disable_soft_keyboard
airplane_on
trap 'airplane_off || true; restore_soft_keyboard || true' EXIT

log "capturing $N communities with no signal"
for name in "${names[@]}"; do
  launch
  unlock
  ui_assert_text "SMART CoMM-R" 30

  capture_mob04 "$name" "Stable"
  # The per-record chip is on the Communities list; the capture grid the app
  # returns to after Send carries only the global sync badge.
  ui_tap_text "Communities"
  ui_assert_text "$name" 30
  ui_assert_text "Waiting to send" 20
  log "queued offline: $name"

  # A process death after every capture. Nothing in memory survives it, so
  # everything asserted after this point is a claim about what was committed.
  force_stop
done

log "$N captures queued, $N process deaths — still no signal"
launch
unlock

# Two different screens, because they answer two different questions and
# neither can answer both (found 2026-07-27):
#
#  * **My Work** counts them. Its cards are titled by *tool* — every one reads
#    "Community Mapping · Waiting to send" — so the tab badge is the only thing
#    there that distinguishes three queued captures from one.
#  * **Communities** names them. Only this list carries the settlement, which
#    is what proves *these* three records specifically survived.
ui_tap_text "My Work"
ui_tap_text "Waiting"
# find_node.py flattens the node's newlines to spaces, so the badge reads
# "Waiting <n> Tab 2 of 4" — not the " / " that ui_screen prints.
ui_assert_text "Waiting $N" 20
ui_tap_text "Communities"
for name in "${names[@]}"; do
  ui_reveal "$name"
done
log "all $N are named on the Communities list and counted as waiting"

# -------------------------------------------------------------- reconnect --

# Back to Capture first: the sync badge lives on the Home/Capture screen only
# (`home_screen.dart`), so waiting for "All data sent" anywhere else would time
# out on a queue that had in fact drained.
ui_tap_text "Capture"
ui_assert_text "SMART CoMM-R" 20

# Nothing is tapped from here on. The reconnect trigger fires because the radio
# came back and a probe confirmed the instance answers — that is the whole
# claim, and tapping "Send now" would quietly replace it with a weaker one.
log "signal returns — the engine must notice by itself"
airplane_off

waited=0
until [ "$waited" -ge "${SYNC_TIMEOUT:-120}" ]; do
  if ui_dump && [ -n "$(ui_find 'All data sent')" ]; then
    log "the banner says: All data sent (after ${waited}s)"
    break
  fi
  sleep 5
  waited=$((waited + 5))
done
[ "$waited" -lt "${SYNC_TIMEOUT:-120}" ] \
  || fail "the queue never drained on its own within ${SYNC_TIMEOUT:-120}s — \
the reconnect trigger is the Phase 5 claim, so this is a real failure"

# Same split as above: My Work counts, Communities names. "Waiting" must have
# emptied — a queue that merely *grew a Sent tab* while still holding records
# would satisfy a per-name check and hide a partial drain.
ui_tap_text "My Work"
ui_tap_text "Sent"
ui_assert_text "Sent $N" 30
ui_tap_text "Waiting"
ui_assert_text "Nothing is waiting to send" 20

ui_tap_text "Communities"
for name in "${names[@]}"; do
  ui_reveal "$name"
done
log "the device shows all $N as Sent, and nothing is left waiting"

# ----------------------------------------------------------- server truth --
#
# Asked of the **database**, because every HTTP channel available here answers
# a different question than the one this scenario is about:
#
#  * `/projects/{id}/communities` lists only **materialized** community rows,
#    and those appear when a supervisor approves — so a capture that synced
#    perfectly reads as missing. This scenario failed on exactly that for a day
#    while all 16 of its records sat safely in the database (2026-07-27).
#  * `/review/` is `403` for a field worker by design.
#  * The re-push/`duplicate` probe — the channel a *device* really has, and what
#    `test/live/sync_roundtrip_live_test.dart` uses — needs the `device_id` and
#    the `client_uuid`s, which live in the handset's SQLCipher store. A shell
#    script cannot read them, so that probe stays in the Dart test where the
#    ids are known by construction.
#
# So: count ingested rows directly. It sees the record the moment the server
# commits it, independently of review state, which is precisely the claim —
# "the server holds exactly n". Local docker-dev only, which is what this
# scenario targets anyway; override the container/credentials if yours differ.
DB_CONTAINER="${DB_CONTAINER:-smart_comm-r-db-1}"
DB_USER="${DB_USER:-postgres}"
DB_NAME="${DB_NAME:-smart_commr}"

docker exec "$DB_CONTAINER" psql -U "$DB_USER" -d "$DB_NAME" -tAc 'SELECT 1' \
  >/dev/null 2>&1 \
  || fail "cannot reach the instance database ($DB_CONTAINER) to verify what \
the server actually stored — is docker-dev up? Override with DB_CONTAINER / \
DB_USER / DB_NAME."

log "asking the instance database what it actually stored"

# One row per settlement name, with its server-side state, so a duplicate and a
# missing record are distinguishable and the state is visible in the log.
server_rows_for() {
  docker exec "$DB_CONTAINER" psql -U "$DB_USER" -d "$DB_NAME" -tAc \
    "SELECT state FROM workflow_submission
      WHERE payload->>'settlement_name' = '$1';" 2>/dev/null | sed '/^$/d'
}

failures=0
for name in "${names[@]}"; do
  states=$(server_rows_for "$name")
  count=$(printf '%s\n' "$states" | sed '/^$/d' | wc -l | tr -d ' ')
  if [ "$count" = "1" ]; then
    log "server holds '$name' exactly once (state: $(printf '%s' "$states"))"
  else
    log "MISMATCH: server holds '$name' $count times (expected 1)"
    failures=$((failures + 1))
  fi
done

[ "$failures" -eq 0 ] \
  || fail "$failures of $N records are missing from, or duplicated in, the \
instance database — this is the ingest itself, not a review-state artefact"

log "PASS — $N captured offline, $N process deaths, reconnect drained the queue \
unattended, and the server stored each record exactly once"
