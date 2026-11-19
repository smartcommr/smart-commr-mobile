#!/usr/bin/env bash
# AC-M-SYS-020-A — the acceptance criterion in full, on a real device:
# airplane mode → complete a capture → force-kill → reboot → the record is
# still queued when the app comes back (BUILD_PLAN 4.6, M-NFR-001).
#
#   bash tool/durability/run.sh                    # attached device/AVD
#   DEVICE=emulator-5554 bash tool/durability/run.sh
#   SKIP_REBOOT=1 bash tool/durability/run.sh       # kill only (faster loop)
#
# Requires a provisioned device (server set, signed in, PIN known — pass it as
# DEV_PIN, default 4321) holding the mob04_community schema. The app stays
# installed throughout: `flutter test`/`flutter drive` uninstall when a run
# ends, which is exactly what a durability scenario must not do.
#
# Later phases reuse tool/durability/adb_lib.sh for their own scenarios.

set -euo pipefail
cd "$(dirname "$0")/../.."
source tool/durability/adb_lib.sh

SETTLEMENT="Durability $(date +%H%M%S)"
DEV_EMAIL="${DEV_EMAIL:-worker@test.ng}"
DEV_PASSWORD="${DEV_PASSWORD:-FieldTest123}"

require_device
resolve_instance_url
discover_geo
install_app
disable_soft_keyboard
trap 'airplane_off || true; restore_soft_keyboard || true' EXIT

log "cold start: $(cold_start_ms) ms (M-NFR-002 budget: 3000)"

# 1. Offline before anything is captured — the field default, and proof that
#    queueing never waits on a network.
airplane_on
launch
unlock
ui_assert_text "SMART CoMM-R" 30

# 2. A complete capture, made entirely offline.
log "capturing a community offline: $SETTLEMENT"
capture_mob04 "$SETTLEMENT" "Stable"
# Where the queued chip actually lives: the Communities list, not the capture
# grid. After Send the app returns to the grid, which shows tools and a global
# sync badge but no per-record status — so asserting "Waiting to send" there
# failed a capture that had in fact been queued perfectly (found 2026-07-27).
ui_tap_text "Communities"
ui_assert_text "$SETTLEMENT" 30
ui_assert_text "Waiting to send" 20
log "captured and queued offline"

# 3. The two ways a field phone loses a running process.
force_stop
launch
unlock
log "checking after the force-kill"
ui_tap_text "Communities"
ui_assert_text "$SETTLEMENT" 30
ui_assert_text "Waiting to send" 20

if [ "${SKIP_REBOOT:-0}" != "1" ]; then
  reboot_and_wait
  log "cold start after reboot: $(cold_start_ms) ms"
  launch
  unlock
  log "checking after the reboot"
  ui_tap_text "Communities"
  ui_assert_text "$SETTLEMENT" 40
  ui_assert_text "Waiting to send" 20
fi

log "PASS — a capture made offline survived a force-kill and a reboot, still queued"
