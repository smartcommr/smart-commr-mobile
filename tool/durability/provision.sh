#!/usr/bin/env bash
# Takes a bare device from "just installed" to "ready to capture": signed in,
# PIN set, schemas and reference data pulled (BUILD_PLAN 5 entry).
#
#   bash tool/durability/provision.sh
#   INSTANCE_URL=http://10.0.0.5:8000 bash tool/durability/provision.sh   # override
#   DEVICE=emulator-5554 DEV_EMAIL=... DEV_PASSWORD=... bash tool/durability/provision.sh
#
# Why this exists as a script rather than a paragraph in a runbook: every
# on-device scenario from Phase 5 onwards needs a provisioned handset, and
# `flutter test` / `flutter drive` **uninstall the app** when a run ends, taking
# provisioning with them (Phase 4 gotcha 6). So this gets re-run often, and it
# has to be repeatable rather than remembered.
#
# The instance URL is baked in with --dart-define, which is also how a real
# organization builds (SAD P-ADR-002): with a preset, first run skips the
# server-setup screen entirely, so there is one less screen to drive blind.
#
# NOTE the LAN IP: from the emulator, 10.0.2.2:8000 reaches a *host*
# `manage.py runserver`, not docker-dev — so this needs the Mac's real LAN
# address, which changes with the network. It is discovered per run
# (`default_lan_ip`) rather than hardcoded; pass INSTANCE_URL to override.

set -euo pipefail
cd "$(dirname "$0")/../.."
source tool/durability/adb_lib.sh

DEV_EMAIL="${DEV_EMAIL:-worker@test.ng}"
DEV_PASSWORD="${DEV_PASSWORD:-FieldTest123}"

require_device
disable_soft_keyboard
trap 'restore_soft_keyboard || true' EXIT

resolve_instance_url

# Provisioning starts from nothing, deliberately: a half-provisioned device is
# the state most likely to make a later scenario fail for the wrong reason.
# SKIP_INSTALL=1 reuses the APK already built (faster when only the script
# changed) while still clearing app data.
log "clean install"
_adb uninstall "$APP_ID" >/dev/null 2>&1 || true
if [ "${SKIP_INSTALL:-0}" != "1" ]; then
  flutter build apk --debug \
    --dart-define=INSTANCE_URL="$INSTANCE_URL" \
    --dart-define=APP_LOCK_IDLE_SECONDS="$APP_LOCK_IDLE_SECONDS" >/dev/null
fi
_adb install -r build/app/outputs/flutter-apk/app-debug.apk >/dev/null

# The clean install above cleared the runtime grants, and MOB-04 asks for
# location the moment its profile section opens — see grant_permissions.
grant_permissions

# **Reboot after a clean install, and it is not optional.** Reinstalling the
# package leaves the accessibility bridge bound to the old one: `uiautomator dump`
# then answers "ERROR: null root node returned by UiTestAutomationBridge" for
# THIS app's windows — permanently, measured over ten minutes — while dumping the
# launcher perfectly a second later. Every caller reads that as its widget being
# missing, so provisioning failed six times running with "expected 'Sign in' on
# screen" over an app that was running, focused, and correct.
#
# Nothing short of a reboot clears it: waiting does not, relaunching does not,
# force-stopping does not. `reboot_and_wait` also dismisses the USB
# "transfer files?" dialog the reboot itself raises, which would otherwise take
# focus from the app it just brought back.
reboot_and_wait

# Re-establish the USB tunnels, because the reboot above destroyed them.
#
# `adb reverse` mappings live in the device's adbd and do not survive a restart,
# so every one set up by `resolve_instance_url` was gone by the time the app
# asked to sign in. The symptom is the most misleading one this harness can
# produce: the handset is plainly online — LTE in the status bar, Wi-Fi
# connected — and the app correctly reports "No internet connection", because
# the only address it was built to talk to is a loopback port that no longer
# forwards anywhere. Provisioning failed at step 1 every time, on a device with
# working internet, against a server that was up.
#
# Cheap and idempotent, so it is simply redone rather than detected.
if ! device_is_emulator; then
  _adb reverse "tcp:${INSTANCE_PORT:-8000}" "tcp:${INSTANCE_PORT:-8000}" >/dev/null 2>&1 \
    && log "USB tunnel re-established after the reboot"
  tunnel_object_storage
fi

airplane_off
launch

# 1. Sign in — the one moment in this app's life that requires a network.
ui_assert_text "Sign in" 30
ui_type_into 0 "$DEV_EMAIL"
ui_type_into 1 "$DEV_PASSWORD"
# Two nodes say "Sign in" — the screen title and the button. The title comes
# first in the dump, and tapping it does nothing.
ui_tap_last "Sign in" 30
sleep 6

# 2. App-lock PIN, entered twice.
ui_assert_text "Create your PIN" 30
enter_pin "$DEV_PIN"
sleep 2
ui_assert_text "Enter it again" 20
enter_pin "$DEV_PIN"
sleep 3
# Biometrics are offered on a device that has them enrolled; a bare AVD does
# not, so this is skipped when absent rather than assumed either way.
if ui_dump && [ -n "$(ui_find 'fingerprint')" ]; then
  log "declining the biometric offer (no enrolled print on a bare AVD)"
  ui_tap_text "PIN only"
fi

# 3. The first-run sync gate: schemas, reference data, projects, communities.
log "waiting for the first-run sync gate"
ui_wait "SMART CoMM-R" 120 >/dev/null || fail "the sync gate never finished — check the backend logs"

# 4. Choose a project.
#
# Not cosmetic, and the reason this step exists (found 2026-07-27): the capture
# grid is fully usable with no project selected, and a submission made that way
# travels with `project: null`. The server accepts it — the contract allows a
# null project — but the record is then attached to nothing, so it never appears
# in `/projects/{id}/communities` and is invisible in every project-scoped view
# a programme officer has. A scenario that skipped this step "passed" on the
# device and left nothing findable on the server.
#
# Discovered from the instance rather than hardcoded, for the same reason the
# geo chain is: which projects a worker is assigned is a property of the data,
# not of this script. Override with DUR_PROJECT.
if [ -z "${DUR_PROJECT:-}" ]; then
  probe_token=$(curl -s -X POST "$HOST_INSTANCE_URL/api/v1/auth/token" \
    -H 'Content-Type: application/json' \
    -d "{\"email\":\"$DEV_EMAIL\",\"password\":\"$DEV_PASSWORD\",\"device_id\":\"provision-probe\"}" \
    | python3 -c 'import sys,json; print(json.load(sys.stdin)["data"]["access"])' 2>/dev/null) || true
  DUR_PROJECT=$(curl -sf "$HOST_INSTANCE_URL/api/v1/projects/" \
    -H "Authorization: Bearer ${probe_token:-}" \
    | python3 -c 'import sys,json; d=json.load(sys.stdin)["data"]; print(d[0]["name"] if d else "")' \
    2>/dev/null) || true
fi
[ -n "${DUR_PROJECT:-}" ] \
  || fail "no assigned projects on $HOST_INSTANCE_URL — a capture cannot be filed"

log "selecting project: $DUR_PROJECT"
ui_tap_text "Choose your project" 30
ui_tap_last "$DUR_PROJECT" 20
sleep 2
if ui_dump && [ -n "$(ui_find 'No project selected')" ]; then
  fail "the project sheet closed but nothing was selected"
fi

log "PASS — provisioned: signed in, PIN $DEV_PIN set, workspace synced,"
log "       project '$DUR_PROJECT' selected"
log "next: bash tool/durability/run.sh   or   bash tool/durability/sync.sh"
