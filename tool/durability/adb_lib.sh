#!/usr/bin/env bash
# Scripted-emulator wrappers reused by every phase's durability run
# (BUILD_PLAN 4.6). Source this; don't run it.
#
# The field realities these model: a phone with no signal in a settlement, an
# aggressive OEM task-killer (Tecno/Infinix/Itel are the actual field
# devices), and a battery that dies before the device ever sees a network.
# Nothing captured may be lost to any of them.
#
# UI is driven by on-screen **labels**, not coordinates: FLAG_SECURE blocks
# screenshots (M-SYS-002), so `uiautomator dump` is the only window in, and a
# label survives layout changes in a way a pixel offset does not. Flutter
# publishes its labels as `content-desc`, not `text` — ui_find matches both,
# which is the whole trick to reading a Flutter screen from a shell.

set -euo pipefail

APP_ID="${APP_ID:-africa.ehealth.smart_commr}"
MAIN_ACTIVITY="${MAIN_ACTIVITY:-.MainActivity}"
DEVICE="${DEVICE:-}"
DEV_PIN="${DEV_PIN:-4321}"
# A scripted run drives the UI at human speed through many screens, and the
# production 5-minute idle lock fires in the middle of it — leaving the script
# staring at a PIN pad it did not expect. BuildConfig documents this override
# for exactly this purpose (--dart-define=APP_LOCK_IDLE_SECONDS). The lock
# itself is tested by test/widgets/lock_flow_test.dart; nothing here is about
# lock timing, so stretching it removes a distraction rather than hiding a bug.
APP_LOCK_IDLE_SECONDS="${APP_LOCK_IDLE_SECONDS:-1800}"
DUMP="${TMPDIR:-/tmp}/commr_ui_dump.xml"
# Resolved relative to the repo root (run.sh cds there); override if you
# source this from somewhere else.
DURABILITY_DIR="${DURABILITY_DIR:-tool/durability}"

_adb() {
  if [ -n "$DEVICE" ]; then adb -s "$DEVICE" "$@"; else adb "$@"; fi
}

log() { printf '\033[1m[durability]\033[0m %s\n' "$*"; }

# The instance URL **the device can actually reach**, verified from the device.
#
# Two ways to get this wrong, and this harness got both (2026-07-27):
#
#  * Picking the Mac's en0 address and assuming it routes. It moved twice in one
#    session (192.168.100.4 ↔ 10.218.92.254) and at one point stopped being
#    reachable at all — while docker-dev was up and answering on localhost the
#    whole time.
#  * Verifying reachability **from the Mac**. provision.sh curl'd the URL from
#    here, passed, and handed the app a URL it could not open — so the sync
#    engine correctly reported "offline" for an hour and the run was read as a
#    Phase 5 defect. The only opinion that matters is the handset's.
#
# `10.0.2.2` is the emulator's alias for the host, so a docker-dev publishing to
# the host's 0.0.0.0:8000 is reachable there regardless of what the Wi-Fi is
# doing. It is tried first on an emulator and only falls back to the LAN address
# — which is what a *physical* handset needs — when it does not answer.
default_lan_ip() {
  local ip
  for iface in en0 en1 en2; do
    ip=$(ipconfig getifaddr "$iface" 2>/dev/null) && [ -n "$ip" ] && {
      printf '%s' "$ip"
      return 0
    }
  done
  ip=$(hostname -I 2>/dev/null | awk '{print $1}')
  printf '%s' "${ip:-127.0.0.1}"
}

# True when the device can open a TCP connection to $1:$2 and get an HTTP reply.
device_can_reach() {
  local host="$1" port="${2:-8000}" out
  # curl first, `nc` only as a fallback.
  #
  # Both binaries exist on every device tried, but the `nc` probe below is a
  # shell-ism — `echo -e` piped into netcat — and Samsung's mksh does not expand
  # `-e`, so on a Note 20 the probe returns empty and the harness concludes the
  # server is unreachable while `curl` from the same shell answers 200. That cost
  # a provisioning run and looked exactly like a network problem.
  #
  # **Any** HTTP status counts, 401 included: the question is "can bytes get to
  # our server", not "is this session valid" — the same reasoning as
  # `ApiClient.probe`, which is deliberately weak for exactly this reason.
  out=$(_adb shell "curl -s -m 6 -o /dev/null -w '%{http_code}' http://$host:$port/api/v1/ 2>/dev/null" 2>/dev/null | tr -d '\r')
  case "$out" in [1-5][0-9][0-9]) return 0 ;; esac

  out=$(_adb shell "echo -e 'GET /api/v1/ HTTP/1.0\r\n\r\n' | nc $host $port 2>/dev/null | head -1" 2>/dev/null | tr -d '\r')
  case "$out" in *HTTP/*) return 0 ;; *) return 1 ;; esac
}

# True when the target is an emulator rather than a handset on someone's desk.
device_is_emulator() {
  case "${DEVICE:-}" in emulator-*) return 0 ;; esac
  [ "$(_adb shell getprop ro.kernel.qemu 2>/dev/null | tr -d '\r')" = "1" ]
}

# Picks a base URL this device can reach, or fails with a message that says so.
#
# Sets **two** variables, and the distinction matters: `INSTANCE_URL` is what
# the handset uses (and what gets baked into the APK), while
# `HOST_INSTANCE_URL` is what *this Mac* must use for its own curls — geo
# discovery, project discovery, the server-side verification at the end of
# sync.sh. They are usually different: `10.0.2.2` is the emulator's alias for
# the host and means nothing here, which broke provisioning the moment the
# device-side fix landed (2026-07-27).
resolve_host_instance_url() {
  local port="${1:-8000}" candidate
  for candidate in 127.0.0.1 "$(default_lan_ip)"; do
    if curl -sf -o /dev/null --max-time 5 "http://$candidate:$port/api/v1/"; then
      HOST_INSTANCE_URL="http://$candidate:$port"
      return 0
    fi
  done
  fail "this Mac cannot reach the instance on port $port (tried 127.0.0.1 and $(default_lan_ip)) — is docker-dev up?"
}

# The **second** tunnel a handset needs, and the one that is easy to forget.
#
# MON-04's photograph does not go to the instance: it goes straight to object
# storage on a presigned url the instance mints (contract §7.7, P-ADR-008). In
# docker-dev that url says `http://localhost:9000`, which on a phone is the
# phone. So a device with a perfectly good API tunnel still cannot upload a
# single byte, and the failure surfaces as **"offline"** on a handset that is
# plainly online — there is nothing in the app or the server log to suggest a
# missing tunnel. Cheap, harmless when object storage is elsewhere, so it is
# always attempted rather than asked for.
tunnel_object_storage() {
  local port="${OBJECT_STORAGE_PORT:-9000}"
  if _adb reverse "tcp:$port" "tcp:$port" >/dev/null 2>&1; then
    log "USB tunnel: the handset's 127.0.0.1:$port now reaches object storage"
  fi
}

resolve_instance_url() {
  if [ -n "${INSTANCE_URL:-}" ]; then
    local h p
    h=$(printf '%s' "$INSTANCE_URL" | sed -E 's#https?://([^:/]+).*#\1#')
    p=$(printf '%s' "$INSTANCE_URL" | sed -E 's#.*:([0-9]+).*#\1#')
    device_can_reach "$h" "${p:-8000}" \
      || fail "the device cannot reach $INSTANCE_URL (the Mac's opinion does not count) — is docker-dev up, and is that address routable from the handset?"
    resolve_host_instance_url "${p:-8000}"
    # Even when the caller named the instance, object storage still needs its
    # own tunnel — an explicit INSTANCE_URL says nothing about where the
    # presigned urls point.
    device_is_emulator || tunnel_object_storage
    log "instance: $INSTANCE_URL (device) · $HOST_INSTANCE_URL (this Mac)"
    return 0
  fi

  local port="${INSTANCE_PORT:-8000}" candidate
  # A handset gets a USB tunnel before anything else is tried.
  #
  # Wi-Fi is not a stable input: mid-session this Note 20 roamed from the Mac's
  # subnet onto another SSID and every LAN address stopped resolving, which reads
  # as "the app stopped syncing" and is not. `adb reverse` puts the instance on
  # the phone's own loopback over the cable, so the run no longer depends on which
  # access point won. Harmless when it fails — the LAN candidates still follow.
  if ! device_is_emulator; then
    if _adb reverse "tcp:$port" "tcp:$port" >/dev/null 2>&1; then
      log "USB tunnel: the handset's 127.0.0.1:$port now reaches this Mac"
      tunnel_object_storage
      # **Trusted, not probed**, and that is the fix rather than a shortcut.
      #
      # `adb reverse` succeeding *is* the guarantee: adb forwards the device's
      # loopback port to this host, so if the Mac is listening — which
      # `resolve_host_instance_url` verifies next — the device can reach it.
      # Probing it adds nothing and can only be wrong, which it was:
      #
      #  * The Note 20's mksh does not expand `echo -e`, so the `nc` probe read a
      #    reachable server as unreachable. That was fixed by preferring `curl`.
      #  * This Infinix **has no curl at all** (`/system/bin/sh: curl: inaccessible
      #    or not found`), so the fix stopped working and the `nc` fallback failed
      #    for the original reason. Provisioning refused to start on a device whose
      #    tunnel was up and working.
      #
      # It also frees the run from Wi-Fi entirely, which matters more than it
      # sounds: this handset turned out to be on **mobile data** (ccmni0), with no
      # route to the Mac's LAN address at all, so every candidate below would have
      # failed however it was probed.
      INSTANCE_URL="http://127.0.0.1:$port"
      resolve_host_instance_url "$port"
      log "instance: $INSTANCE_URL (device, over the cable) · $HOST_INSTANCE_URL (this Mac)"
      return 0
    fi
    tunnel_object_storage
  fi
  for candidate in 127.0.0.1 10.0.2.2 "$(default_lan_ip)"; do
    if device_can_reach "$candidate" "$port"; then
      INSTANCE_URL="http://$candidate:$port"
      resolve_host_instance_url "$port"
      log "instance: $INSTANCE_URL (device) · $HOST_INSTANCE_URL (this Mac)"
      return 0
    fi
    log "device cannot reach $candidate:$port — trying the next address"
  done
  fail "no reachable instance: tried the USB tunnel, 10.0.2.2 and $(default_lan_ip) on port $port from the device itself"
}

# Refuses to go on when something else has taken the screen.
#
# A scenario is a long sequence of coordinate taps, and it has no idea what is in
# front of it. When an incoming call arrived mid-run on a physical handset, the
# script kept tapping at the coordinates it had planned — into the dialer, and then
# into whatever the dialer left behind. Nothing crashed; the run simply drove
# somebody else's app for a while and then reported a confusing failure.
#
# On an emulator this never came up. On a phone with a SIM in it, tapping blind is
# not an acceptable default, so every tap goes through here first.
APP_PACKAGE="${APP_PACKAGE:-africa.ehealth.smart_commr}"

app_has_focus() {
  # The grep runs **on the device** and the result is compared as a string.
  # Piping `dumpsys window` into `grep -m1` locally makes grep close the pipe as
  # soon as it matches, `dumpsys` takes SIGPIPE, and the pipeline reports failure —
  # so the guard fired on a perfectly focused app and aborted the run. A safety
  # check that cries wolf gets deleted, which is worse than not having one.
  local focus
  focus=$(_adb shell "dumpsys window | grep mCurrentFocus" 2>/dev/null | tr -d '\r' | tr '\n' ' ')
  case "$focus" in *"$APP_PACKAGE"*) return 0 ;; *) return 1 ;; esac
}

require_app_focus() {
  app_has_focus && return 0
  # One retry: a transient system window (a toast, a permission prompt closing)
  # can steal focus for a moment without anything being wrong.
  sleep 2
  app_has_focus && return 0
  fail "something else has the screen — the app is not focused. An incoming call, \
a system dialog, or the app was killed. Refusing to tap blind; \
current focus: $(_adb shell "dumpsys window | grep mCurrentFocus" 2>/dev/null | tr -d '\r' | tr '\n' ' ')"
}

# Prints every label currently on screen. A script driving a UI it cannot see
# fails with "X never appeared", which is useless on its own — what is needed is
# what *did* appear, and that is almost always the answer (a lock screen, a
# dialog, the previous screen still there).
# Prints every label currently on screen. A script driving a UI it cannot see
# fails with "X never appeared", which is useless on its own — what is needed is
# what *did* appear, and that is almost always the answer (a lock screen, a
# dialog, the previous screen still there).
#
# Delegates to `find_node.py --list` rather than parsing the dump itself. It used
# to carry its own copy of the attribute regex, and that copy never got the
# single-quote fix `_raw_attr` documents: `uiautomator` switches an attribute's
# delimiter to `'` when the value contains a `"`, so **every diagnostics entry**
# — whose detail is JSON — was invisible here, and a full Sync log printed as an
# empty screen. Third time that has fooled somebody on this project, and worst of
# all `fail()` prints this, so the bug hid the evidence exactly when it mattered.
# One parser now, in one file.
ui_screen() {
  ui_dump || { echo "  (could not read the screen)"; return 0; }
  python3 "$DURABILITY_DIR/find_node.py" --list "$DUMP"
}

fail() {
  printf '\033[31m[durability] FAIL:\033[0m %s\n' "$*" >&2
  printf '\033[1m[durability]\033[0m what was on screen:\n' >&2
  ui_screen >&2 || true
  exit 1
}

require_device() {
  if [ -z "$DEVICE" ]; then
    DEVICE=$(adb devices | awk 'NR>1 && $2=="device" {print $1; exit}')
  fi
  [ -n "$DEVICE" ] || fail "no attached device — start an AVD first"
  log "device: $DEVICE"
}

# Answers the runtime permission prompts up front, because a system dialog is
# the one thing this harness cannot drive reliably: its wording and button
# order are the OEM's and the Android version's, not ours, and it is drawn by
# a different process so it does not even carry the app's labels.
#
# Found the hard way (2026-07-27): a *clean* install clears the grants, and
# MOB-04 asks for location the moment the profile section opens (4.2's auto-fix
# on section open). The scenario then failed with "'Settlement name' never came
# into view", which is true and completely misleading — the form was behind
# Android's location dialog the whole time.
#
# Granting rather than tapping is also the more honest starting state: a real
# handset answers this prompt once, on the first capture, and never again. The
# scenarios are about what happens on days two to ninety.
grant_permissions() {
  local granted=0
  for permission in \
    android.permission.ACCESS_FINE_LOCATION \
    android.permission.ACCESS_COARSE_LOCATION \
    android.permission.POST_NOTIFICATIONS \
    android.permission.CAMERA; do
    # A permission the manifest does not declare (or that this API level does
    # not know) makes `pm grant` fail loudly; none of them are worth aborting a
    # run over, so each is tried on its own terms.
    if _adb shell pm grant "$APP_ID" "$permission" >/dev/null 2>&1; then
      granted=$((granted + 1))
    fi
  done
  log "granted $granted runtime permissions (no system dialog will interrupt)"
}

# Rebuild + reinstall over the top, keeping app data.
#
# INSTANCE_URL must be passed through. A rebuild without it produces a binary
# whose compile-time preset is empty, and ServerConfig then falls back to the
# SharedPreferences value — which a preset build never wrote, because the preset
# is exactly what let first run skip the server-setup screen. The device would
# come back up *unprovisioned* with its data intact but unreachable. Set
# SKIP_INSTALL=1 to run against whatever is already on the device.
#
# **RELEASE, not debug — changed 2026-08-04 at Salim's direction (BUILD_PLAN
# 12.2), and it is the most consequential line in this file.**
#
# Every scenario in this directory used to install a debug APK, which means the
# whole verified history of this app — durability, sync round trips, Hausa walks,
# the media pipeline — was a set of claims about an artifact nobody installs.
# What made that concrete rather than theoretical: R8 does not run in debug, and
# the release build **did not start at all**. It died in handleBindApplication
# with `NoSuchMethodException: androidx.work.impl.WorkDatabase_Impl.<init>`,
# because Room constructs its generated implementation by name and R8 had removed
# the constructor. Eleven phases of green on-device results could not have seen
# it, and a pilot would have found it on the first handset.
#
# Costs of the switch, accepted: builds take longer, and there is no Dart VM
# service to attach to — which only `widget_tree.dart` needs, and no scenario in
# here uses it (attach `flutter run` by hand for that, as its own docs say).
# `--dart-define` works identically in release, so APP_LOCK_IDLE_SECONDS and
# INSTANCE_URL still do their jobs.
#
# Set DEBUG_APK=1 to go back to a debug build for one run — for diagnosis, never
# for a verification anybody is going to quote.
install_app() {
  if [ "${SKIP_INSTALL:-0}" = "1" ]; then
    log "using the app already installed (SKIP_INSTALL=1)"
    grant_permissions
    return 0
  fi

  local mode apk
  if [ "${DEBUG_APK:-0}" = "1" ]; then
    mode="--debug"
    apk="build/app/outputs/flutter-apk/app-debug.apk"
    log "building and installing a DEBUG apk (DEBUG_APK=1) — diagnosis only:"
    log "  R8 does not run in debug, so this is not the artifact that ships"
  else
    mode="--release"
    # One ABI, matching the device, so the install is the ~26 MB a handset
    # actually takes rather than a 75 MB fat APK.
    apk="build/app/outputs/flutter-apk/app-$(device_abi)-release.apk"
    log "building and installing a RELEASE apk (the artifact that ships)"
  fi

  if [ -n "${INSTANCE_URL:-}" ]; then
    flutter build apk $mode --split-per-abi \
      --dart-define=INSTANCE_URL="$INSTANCE_URL" \
      --dart-define=APP_LOCK_IDLE_SECONDS="$APP_LOCK_IDLE_SECONDS" >/dev/null
  else
    flutter build apk $mode --split-per-abi \
      --dart-define=APP_LOCK_IDLE_SECONDS="$APP_LOCK_IDLE_SECONDS" >/dev/null
  fi

  if [ ! -f "$apk" ]; then
    fail "expected $apk after the build — no artifact for this device's ABI"
  fi
  # -r keeps app data, which is the point: the capture must outlive installs.
  _adb install -r "$apk" >/dev/null
  grant_permissions
}

# The device's primary ABI, for picking one split APK out of the three.
device_abi() {
  local abi
  abi=$(_adb shell getprop ro.product.cpu.abi 2>/dev/null | tr -d '\r')
  case "$abi" in
    arm64-v8a|armeabi-v7a|x86_64) printf '%s\n' "$abi" ;;
    # An x86 emulator reports i686/x86; the project builds no such split, and
    # x86_64 is what those images actually run.
    x86) printf 'x86_64\n' ;;
    *) printf 'arm64-v8a\n' ;;
  esac
}

# ---------------------------------------------------------------- UI driving

# **This costs ~2.5 seconds**, and that matters whenever the thing being asserted
# on has a life of its own. uiautomator walks the tree, writes it to /sdcard and
# it is then `cat`-ed back over adb — so a dump reads the screen as it was up to
# a couple of seconds ago. A default SnackBar lives four. `sleep 2.5; ui_dump`
# therefore finishes reading at about the moment one disappears, and the failure
# looks exactly like the app never showing it. Do not add a settle sleep before
# dumping for anything transient; the dump is the settle.
# Reads the current screen into $DUMP. Returns non-zero when it could not.
#
# **The device-side file is deleted FIRST, and that line is the whole point of
# this function** (found on an Infinix, Phase 11.1). Some windows cannot be
# dumped at all — `uiautomator` answers
# `ERROR: null root node returned by UiTestAutomationBridge` and writes nothing.
# Without the `rm`, the *previous* dump is still sitting on the device, so `cat`
# succeeds and hands the caller the screen that was there **before**, and
# `ui_screen` prints a page the device is no longer showing. It reads as "the app
# never left that screen", which is the exact opposite of the truth.
#
# Same family as Phase 9's "reveal, never wait" and Phase 10's viewport read as
# an absence: the failure produces a plausible answer instead of an error.
#
# The case that found it is worth stating precisely, because the obvious reading
# is wrong. The Transsion camera the MON-04 intent opens **is** dumpable — its
# shutter, done and cancel controls all carry resource-ids. What is not dumpable
# is that camera after it has idled a few seconds into **power-saving mode**
# ("The camera enters power saving mode / Double click on the screen to wake
# up"), which has no node tree. So the fix for a scripted camera leg is to wake
# it and dump it, not to fall back to fixed coordinates. `screencap` is the tool
# for a genuinely undumpable window — it works on any app but this one, because
# FLAG_SECURE is ours.
# **Retried, because `uiautomator` dies on its own and says so only in passing.**
# On the Infinix it periodically answers `Killed` — the OEM reaps the
# instrumentation under memory pressure, which a long run full of clean installs
# produces reliably. A single attempt then returns 1, and every caller reports
# whatever it was looking for as missing: "expected 'Sign in' on screen", "could
# not read the screen", "neither the lock screen nor Home appeared". None of
# those name the real fault, and chasing them cost most of a session
# (2026-08-06).
#
# Three attempts with a pause between them clears the transient case. The
# persistent case — where the service stays dead until the device is rebooted —
# is reported as such rather than as a missing widget, so the next person reads
# "uiautomator is wedged" instead of doubting the app.
ui_dump() {
  # Six attempts with escalating waits, not three quick ones. After a **clean
  # install** the accessibility bridge loses its binding to the reinstalled
  # package: `uiautomator` answers "null root node" for that app's windows for
  # tens of seconds while still dumping the launcher perfectly. That asymmetry is
  # what makes it look like the app is broken — it is the only window that cannot
  # be read. Measured 2026-08-06: the app was running with a pid, focused, and
  # showed "Sign in" correctly a minute later.
  local attempt out
  for attempt in 1 2 3 4; do
    _adb shell rm -f /sdcard/commr_ui.xml >/dev/null 2>&1 || true
    out=$(_adb shell uiautomator dump /sdcard/commr_ui.xml 2>&1 | tr -d '\r')
    case "$out" in
      *"null root node"*)
        # Not a wedge: there is no window to dump because **the screen is off or
        # locked**. A long run turns the display off between steps, and every
        # caller then reports its widget as missing. Wake it and try again —
        # this is the documented recovery (Phase 7) and it belongs here rather
        # than in each scenario.
        _adb shell input keyevent KEYCODE_WAKEUP >/dev/null 2>&1 || true
        _adb shell wm dismiss-keyguard >/dev/null 2>&1 || true
        sleep 3
        continue
        ;;
      *Killed*|*ERROR*|*error*)
        [ "$attempt" -lt 4 ] && sleep 3
        continue
        ;;
    esac
    if _adb shell cat /sdcard/commr_ui.xml > "$DUMP" 2>/dev/null && [ -s "$DUMP" ]; then
      return 0
    fi
    [ "$attempt" -lt 4 ] && sleep 3
  done
  log "WARNING: uiautomator would not produce a dump after 4 tries (last: ${out:-empty})."
  log "         This is the service dying, not the app — recover with: adb reboot"
  return 1
}

# Centre coordinates of the first node whose label contains $1 (see
# find_node.py for why a Flutter dump needs a per-node parse). Extra args pass
# through to find_node.py: `ui_find --last 'Sign in'`.
ui_find() {
  python3 "$DURABILITY_DIR/find_node.py" "$@" "$DUMP" || true
}

# Waits for a label to appear, then prints its coordinates. $2 = timeout seconds.
ui_wait() {
  local needle="$1" timeout="${2:-20}" waited=0 coords
  while [ "$waited" -lt "$timeout" ]; do
    if ui_dump; then
      coords=$(ui_find "$needle")
      if [ -n "$coords" ]; then echo "$coords"; return 0; fi
    fi
    sleep 2
    waited=$((waited + 2))
  done
  return 1
}

ui_tap_text() {
  require_app_focus
  local coords
  coords=$(ui_wait "$1" "${2:-20}") || fail "'$1' never appeared on screen"
  # shellcheck disable=SC2086
  _adb shell input tap $coords
  sleep 1.5
}

# Taps the *last* node carrying the label. Screen titles and the buttons that
# act on them routinely share their wording, and the button is always the lower
# of the two — tapping the title silently does nothing, which is the most
# confusing possible failure in a blind script.
ui_tap_last() {
  local needle="$1" timeout="${2:-20}" coords
  ui_wait "$needle" "$timeout" >/dev/null \
    || fail "'$needle' never appeared on screen"
  coords=$(ui_find --last "$needle")
  [ -n "$coords" ] || fail "'$needle' vanished between dumps"
  # shellcheck disable=SC2086
  _adb shell input tap $coords
  sleep 1.5
}

# Taps whichever of the given labels is on screen first.
#
# For the handful of places a scenario must act *before* it can force the
# language — the Settings tab it reaches to switch to English is itself
# labelled in the language it is trying to leave. Listing both spellings is
# uglier than a lookup but it is honest about the dependency, and it fails
# loudly with all the labels it tried rather than timing out on one.
ui_tap_any() {
  require_app_focus
  local timeout=20 label coords waited=0
  while [ "$waited" -lt "$timeout" ]; do
    if ui_dump; then
      for label in "$@"; do
        coords=$(ui_find --last "$label")
        if [ -n "$coords" ]; then
          # shellcheck disable=SC2086
          _adb shell input tap $coords
          sleep 1.5
          return 0
        fi
      done
    fi
    sleep 2
    waited=$((waited + 2))
  done
  fail "none of these appeared on screen: $*"
}

ui_assert_text() {
  ui_wait "$1" "${2:-20}" >/dev/null || fail "expected '$1' on screen"
  log "saw: $1"
}

ui_type() {
  _adb shell input text "${1// /%s}"
  sleep 0.5
}

# Takes the soft keyboard out of the run entirely, and restores it afterwards.
#
# The keyboard causes two silent failures, both found on 2026-07-27: a swipe
# across it is **glide typing** (Android appends a word per swipe to the field
# just filled), and taps aimed at widgets *behind* it land on the keyboard,
# because uiautomator still reports those widgets at their normal coordinates.
#
# Dismissing it per-field was tried first and is not safe on this app. BACK is
# only swallowed by the IME while it is genuinely up; `mInputShown` still reads
# true while it animates away, and the key then reaches Flutter as a route pop
# — which backed provisioning out to the Android launcher mid-login. There is
# no reliable adb "hide the keyboard" that does not go through a key event.
#
# So it is disabled for the duration instead. `input text` injects below the
# IME layer and keeps working without one, which makes this both simpler and
# stronger than dismissing: with no keyboard there is nothing to cover a tap
# and nothing to glide-type into.
_saved_ime=""

# Keeps the soft keyboard out of the way — by a different route on an emulator
# than on a handset, and the difference is the whole point.
#
# **Why anything is needed.** A swipe across a visible keyboard is *glide typing*:
# Android inserts a word per gesture into the field just filled, and nothing in the
# log says so (2026-07-27). Scrolling therefore must never happen with a keyboard up.
#
# **Emulator: remove the IMEs.** Simple, total, and proven across every scenario.
#
# **Handset: leave them alone and hide after typing instead.** Disabling them on a
# Samsung makes things *worse*, not better, and it took several diagnoses to see why:
# with no IME installed the framework still opens an input session on focus
# (`mInputShown=true`) but there is no IME window to draw or to dismiss — and that
# phantom session swallows taps aimed at anything low on the screen. `uiautomator`
# keeps reporting the button at its true coordinates, so the dump insists it is
# there while tap after tap does nothing, and BACK cannot clear the session because
# there is no IME to consume it. Leaving a real keyboard installed and pressing BACK
# after each `ui_type_into` clears the session properly, and the keyboard is down
# before any swipe — the same protection by a route the OEM understands.
disable_soft_keyboard() {
  _saved_ime=""
  _saved_imes=""
  if ! device_is_emulator; then
    log "soft keyboard left installed (handset): hidden after each field instead"
    return 0
  fi
  _saved_ime=$(_adb shell settings get secure default_input_method 2>/dev/null \
    | tr -d '\r' || true)
  _saved_imes=$(_adb shell ime list -s 2>/dev/null | tr -d '\r' || true)
  [ -n "$_saved_imes" ] || return 0
  local ime
  while IFS= read -r ime; do
    [ -n "$ime" ] || continue
    _adb shell ime disable "$ime" >/dev/null 2>&1 || true
  done <<EOF
$_saved_imes
EOF
  log "soft keyboards disabled for this run (input text still works)"
}

# Puts back whatever was disabled. Thorough on purpose: leaving somebody's phone
# with no keyboard would be a worse outcome than any test failure.
restore_soft_keyboard() {
  local ime
  if [ -n "${_saved_imes:-}" ]; then
    while IFS= read -r ime; do
      [ -n "$ime" ] || continue
      _adb shell ime enable "$ime" >/dev/null 2>&1 || true
    done <<EOF
$_saved_imes
EOF
  fi
  [ -n "${_saved_ime:-}" ] && _adb shell ime set "$_saved_ime" >/dev/null 2>&1 || true
  _saved_ime=""
  _saved_imes=""
}

# One screen's worth of scroll, sized from the device rather than hardcoded.
#
# A swipe is the one unavoidable coordinate gesture in this harness: there is no
# label to tap that means "scroll". It is kept *relative* — a fraction of the
# actual screen — so it survives a different AVD resolution, and it is only ever
# used to bring a label into view, never to hit a target.
_ui_swipe() {
  local from_pct="$1" to_pct="$2" size w h
  # `wm size` prints ONE line on an emulator and TWO on a phone that is running
  # below its panel's native resolution:
  #
  #     Physical size: 1440x3088
  #     Override size: 1080x2316
  #
  # Samsung ships FHD+ on a WQHD+ panel, so both lines appear and a naive
  # `awk '{print $2}'` returns both — the arithmetic below then dies with
  # "value too great for base (error token is 1440x3088)". Every scroll silently
  # became a no-op, which on a lazy list is indistinguishable from the row never
  # having synced. That is how this looked for a whole run on a Note 20.
  #
  # The **override** is the one to use when present: it is the coordinate space
  # `input swipe` works in, so scrolling by the physical size would overshoot by
  # a third even once it parsed.
  size=$(_adb shell wm size | tr -d '\r' \
    | awk -F': ' '/Override size/{o=$2} /Physical size/{p=$2} END{print (o != "" ? o : p)}')
  w=${size%x*}
  h=${size#*x}
  _adb shell input swipe \
    $((w / 2)) $((h * from_pct / 100)) \
    $((w / 2)) $((h * to_pct / 100)) 400
  sleep 1.5
}

# A horizontal swipe, for a PageView rather than a scroll — REP-07's tally shows
# one household per page and the next is a swipe away.
#
# Shares [_ui_swipe]'s reading of `wm size` for the same reason it exists: the
# override resolution is the coordinate space `input swipe` works in, and a
# hardcoded pair of pixel columns is a gesture that works on one handset.
#
# Vertically centred on the page rather than the screen, so the gesture starts on
# the card and not on the totals bar above it or the section's Done bar below.
_ui_swipe_horizontal() {
  local from_pct="$1" to_pct="$2" size w h
  size=$(_adb shell wm size | tr -d '\r' \
    | awk -F': ' '/Override size/{o=$2} /Physical size/{p=$2} END{print (o != "" ? o : p)}')
  w=${size%x*}
  h=${size#*x}
  _adb shell input swipe \
    $((w * from_pct / 100)) $((h / 2)) \
    $((w * to_pct / 100)) $((h / 2)) 300
  sleep 1.5
}

ui_page_next() { _ui_swipe_horizontal 85 15; }
ui_page_prev() { _ui_swipe_horizontal 15 85; }

# Confined to the top half of the screen, and that is not a detail.
#
# A swipe that crosses the soft keyboard is **glide typing**, and Android
# obligingly inserts a word for each one. Scrolling with the IME up after
# filling a field appended a word per swipe to the field just filled:
# `P5-121029-1 to to to to to to to to` (2026-07-27). Nothing in the log said
# so — the script had typed the right value and the screen quietly disagreed.
# The keyboard covers roughly the bottom 40–45% of a 1080×2400 handset, so
# every gesture here stays above it and scrolls the form instead of typing
# into it.
ui_scroll_down() { _ui_swipe 50 18; }
ui_scroll_up() { _ui_swipe 18 50; }

# Both ends of a scrollable form, for the one addressing scheme that survives a
# blind channel: *position*.
#
# Anchoring a text box on a neighbouring label was tried first and is not
# reliable (2026-07-27) — `--input-under` picks the first EditText below the
# first node matching the anchor, and when a scroll leaves the anchor and the
# box on opposite sides of the fold it silently targets a different field. It
# put "Stable" in the settlement-name box and left the form invalid, which the
# script could not see. Scrolling to a known end and counting boxes from there
# cannot mistarget: at the top of MOB-04's profile section the only text boxes
# are settlement name (0) and population (1); at the foot, security situation
# is the only one.
ui_scroll_top() {
  local i
  for (( i=0; i<8; i++ )); do ui_scroll_up; done
  ui_dump || true
}

ui_scroll_bottom() {
  local i
  for (( i=0; i<8; i++ )); do ui_scroll_down; done
  ui_dump || true
}

# Scrolls until $1 is on screen, in **either** direction. Forms in this app are
# taller than a phone, and `uiautomator dump` reports only what is visible — so
# a field off-screen is, as far as a blind script is concerned, absent.
#
# Why it rewinds to the top rather than only scrolling down (found 2026-07-27):
# a down-only search silently assumes the form is never already past the target,
# and MOB-04 breaks that assumption. Granting the location permission let 4.2's
# auto-fix-on-section-open render the GPS block, which leaves the profile
# section scrolled near its foot — so "Settlement name", four fields *above*,
# could never be found and six more downward scrolls only made it worse. The
# failure read as "the field is missing"; the field was behind us.
ui_reveal() {
  local needle="$1" tries="${2:-8}" i

  if ui_dump && [ -n "$(ui_find "$needle")" ]; then return 0; fi

  # Rewind, checking as we go: the target may be just above the fold.
  for (( i=0; i<tries; i++ )); do
    ui_scroll_up
    if ui_dump && [ -n "$(ui_find "$needle")" ]; then return 0; fi
  done

  # From the top, everything left is below.
  for (( i=0; i<tries; i++ )); do
    ui_scroll_down
    if ui_dump && [ -n "$(ui_find "$needle")" ]; then return 0; fi
  done

  fail "'$needle' never came into view after $tries scrolls each way"
}

# Types $2 into the first text input below the label $1.
#
# **$1 is an anchor, not the field's own label**, and that distinction is the
# whole reason this is subtle. Flutter hands a text field's label to Android as
# `hintText`, and `uiautomator dump` has no column for hints — so a text box
# appears in the XML with an empty `content-desc` no matter what it is called
# on screen (Android's own heuristic even flags it `NAF="true"`). Searching for
# "Settlement name" therefore cannot work and never could. What *is* reliably
# in the dump is every neighbouring widget that is not a text box: pickers,
# tile groups, headings. So a text field is addressed by the labelled thing
# immediately above it — for MOB-04, the "Settlement" picker anchors
# settlement_name and the "Accessibility" tile group anchors security_situation.
#
# The anchor has to be *and stay* on screen together with its input, which one
# `ui_reveal` does not guarantee: revealing a heading often leaves the box just
# below the fold. Hence the nudge-and-retry — small scrolls, so the anchor does
# not leave the top while the input arrives at the bottom.
ui_fill() {
  local label="$1" value="$2" coords i
  ui_reveal "$label"
  for (( i=0; i<4; i++ )); do
    coords=$(ui_find --input-under "$label")
    [ -n "$coords" ] && break
    _ui_swipe 60 45
    ui_dump || true
  done
  [ -n "$coords" ] || fail "no text input under the anchor '$label'"
  # shellcheck disable=SC2086
  _adb shell input tap $coords
  sleep 1
  _adb shell input keyevent 123 >/dev/null 2>&1 || true
  local dels=''
  for _ in $(seq 1 60); do dels+='67 '; done
  # shellcheck disable=SC2086
  _adb shell input keyevent $dels >/dev/null 2>&1 || true
  ui_type "$value"
  ui_hide_keyboard
}

# Closes the input-method window, and **only** when one is actually open.
#
# This is the helper the Phase 5 notes said `ui_type_into` ended with; it was
# never written, and on an emulator nothing missed it. On a physical Samsung it is
# the difference between a working scenario and an inexplicable one: after typing,
# an input-method window covers the lower part of the screen and swallows every
# tap aimed at anything behind it — `uiautomator` keeps reporting the widget at
# its normal coordinates, so the dump says the button is right there and the taps
# do nothing. It eats BACK too, which is why the sheet would not even dismiss.
# Three separate diagnoses were spent on that before a tap near the top of the
# screen worked and gave the game away.
#
# Conditional on `mInputShown`, deliberately: an unconditional BACK when no IME is
# up pops the Flutter route instead, which is a different silent failure — the
# scenario carries on driving the wrong screen.
ui_hide_keyboard() {
  local shown
  shown=$(_adb shell dumpsys input_method 2>/dev/null | tr -d '\r' \
    | grep -oE 'mInputShown=(true|false)' | head -1)
  case "$shown" in
    *true)
      _adb shell input keyevent 4
      sleep 1
      ;;
  esac
}

# Chooses $2 from the picker opened by tapping the field labelled $1.
#
# Types into the picker's search box rather than scrolling to the option, for a
# blunt reason: `uiautomator dump` reports only what is **on screen**. The state
# picker lists 37 states alphabetically, so "Kano" is simply not in the dump
# until something scrolls it into view — and a scroll gesture is exactly the
# pixel-coordinate fragility this harness avoids. Every picker in the app has a
# search field (M-UI pickers), so searching is both robust and what a worker
# actually does with a list that long.
ui_pick_option() {
  local field="$1" option="$2"
  ui_tap_text "$field"
  # The sheet's search box is its only text input.
  ui_type_into 0 "$option"
  # The *last* match, not the first: once the search box contains "Abia", the
  # box itself matches the needle and comes first in the dump — tapping it just
  # re-focuses the search field and the sheet never closes.
  ui_tap_last "$option" 15
}

# Focuses the $1-th text input on screen (0-based) and replaces its contents
# with $2.
#
# Addressed by order, not by label: Flutter merges a field's label into the
# field's own semantics node, while uiautomator reports the visible label as a
# separate static-text node *above* the input. Tapping that label focuses
# nothing and the typed characters are silently discarded — which looks exactly
# like a validation bug in the app.
#
# The field is cleared first because `input text` inserts at the cursor. On a
# re-run, or on a resumed draft, typing would append to what is already there
# and the later assertion would hunt for a settlement name that never existed.
#
# Note what is deliberately *absent*: no ESCAPE afterwards to dismiss the
# keyboard. Flutter routes ESCAPE to a route pop, so "dismissing the keyboard"
# closed the picker sheet whose search box had just been filled in, and the
# caller then waited for an option that could no longer be on screen. Nothing
# needs dismissing anyway — uiautomator reports the whole form with the IME up.
ui_type_into() {
  require_app_focus
  local index="$1" value="$2" coords
  ui_dump || fail "could not read the screen"
  coords=$(ui_find --nth-class EditText "$index")
  [ -n "$coords" ] || fail "no text input #$index on screen"
  # shellcheck disable=SC2086
  _adb shell input tap $coords
  sleep 1
  # End-of-text, then a burst of deletes in a single round trip — enough for any
  # field in this app.
  _adb shell input keyevent 123 >/dev/null 2>&1 || true
  local dels=''
  for _ in $(seq 1 60); do dels+='67 '; done
  # shellcheck disable=SC2086
  _adb shell input keyevent $dels >/dev/null 2>&1 || true
  ui_type "$value"
}

# ------------------------------------------------------------ app lifecycle

# **Verifies the process actually started, and retries.** `am start -W` waits for
# the activity, unlike monkey — but immediately after a clean install it can
# return having started nothing, because the OEM's package manager is still
# settling the freshly written package. The old version slept 3 s and returned
# regardless, so the caller went on to assert on a screen belonging to the
# launcher, and reported "expected 'Sign in' on screen" — a message about the app
# for a fault in the launch. Cost a long diagnosis on 2026-08-06, where the app
# started perfectly every time it was tried by hand.
#
# Also wakes the screen first: a dark display makes every later dump answer
# "null root node", which reads as a missing widget rather than an unlit phone.
launch() {
  log "launching"
  local attempt pid
  for attempt in 1 2 3; do
    _adb shell input keyevent KEYCODE_WAKEUP >/dev/null 2>&1 || true
    _adb shell am start -W -n "$APP_ID/$MAIN_ACTIVITY" >/dev/null 2>&1
    sleep 3
    pid=$(_adb shell pidof "$APP_ID" 2>/dev/null | tr -d '\r' | awk '{print $1}')
    if [ -n "$pid" ]; then
      [ "$attempt" -gt 1 ] && log "  (started on attempt $attempt)"
      return 0
    fi
    log "  the app did not start (attempt $attempt) — retrying"
    sleep 4
  done
  fail "the app would not start after 3 attempts. It is installed; \`am start\` returns
without a process. Usually the package manager still settling after a clean
install — try again, or reboot the handset."
}

# Taps a PIN into the on-screen pad, digit by digit. The pad is a grid of
# Flutter buttons, so each key has to be located in a fresh dump — `input text`
# does not reach it.
enter_pin() {
  local pin="$1" digit coords
  for (( i=0; i<${#pin}; i++ )); do
    digit="${pin:$i:1}"
    ui_dump
    # `--exact`: a bare `ui_find 1` matches any label *containing* "1", so it can
    # tap a heading or a status line instead of the key. Same trap as "No"
    # matching "Non-functional" — a digit is an exact label or nothing.
    coords=$(ui_find --exact "$digit") || true
    [ -n "$coords" ] || fail "PIN pad key '$digit' not found"
    # shellcheck disable=SC2086
    _adb shell input tap $coords
    sleep 0.5
  done
}

# Enters the dev PIN if the lock screen is up; a no-op otherwise.
# Waits for the app to draw *something recognisable*, then unlocks if it needs
# unlocking.
#
# The single-glance version of this raced and lost (2026-07-27): a debug build
# cold-starts in ~10 s, so `launch; unlock` looked at a blank frame, found no
# PIN pad, and returned "unlocked". The pad then appeared and every later step
# tapped at it, failing 30 s afterwards as "expected 'SMART CoMM-R'" — a
# diagnostic pointing at the wrong screen entirely.
#
# So the wait is for either outcome: locked (unlock it) or already home (carry
# on). On timeout it returns cleanly rather than failing, because the caller's
# own assertion names the screen it wanted and produces the better message.
#
# Language-agnostic on purpose (2026-07-29): the app ships in English and
# Hausa, the choice is a stored preference, and a scenario that leaves it in
# Hausa stranded the next run at a lock screen reading "Shigar da PIN ɗinka".
# Matching the English title alone made unlock a coin toss on whatever the
# previous session last did.
#
# Both spellings of `pinVerifyTitle` are listed rather than keying on the pad's
# "Delete" key, which *looks* language-independent but only because Flutter has
# no `ha` MaterialLocalizations and falls back to English — a coincidence, not
# a property. A third language adds one line here.
LOCK_TITLES=('Enter your PIN' 'Shigar da PIN')

_on_lock_screen() {
  local title
  for title in "${LOCK_TITLES[@]}"; do
    [ -n "$(ui_find "$title")" ] && return 0
  done
  return 1
}

# True once Home is on screen — the only proof an unlock actually worked.
_on_home() {
  [ -n "$(ui_find 'SMART CoMM-R')" ]
}

unlock() {
  local waited=0 timeout="${UNLOCK_TIMEOUT:-60}" attempt

  # Wait for the app to show *something* we recognise. A debug build cold-starts
  # in ~10 s, so a single glance at a blank frame proves nothing.
  while [ "$waited" -lt "$timeout" ]; do
    if ui_dump; then
      _on_home && return 0
      _on_lock_screen && break
    fi
    sleep 2
    waited=$((waited + 2))
  done

  if ! ui_dump || ! _on_lock_screen; then
    _on_home && return 0
    fail "neither the lock screen nor Home appeared within ${timeout}s"
  fi

  # Two attempts, and the PIN entry is VERIFIED rather than assumed.
  #
  # This used to enter the PIN, `sleep 3` and `return 0` unconditionally — so a
  # tap that missed (a pad not yet laid out on a cold start, a digit matched as a
  # substring) left the app sitting on the PIN screen while the helper reported
  # success. Every later step then failed complaining that some label was
  # missing, which is a description of the symptom and not of the cause. It cost
  # two runs on 2026-07-30 before the pattern was obvious.
  #
  # A failed attempt is recovered by relaunching rather than by pressing the
  # pad's Delete key: that key is only English by accident (Flutter ships no `ha`
  # MaterialLocalizations), so a scenario that left the app in Hausa cannot rely
  # on it. A fresh launch always gives a fresh, empty pad.
  for attempt in 1 2; do
    log "unlocking with the dev PIN (attempt $attempt)"
    enter_pin "$DEV_PIN"
    local settled=0
    while [ "$settled" -lt 20 ]; do
      sleep 2
      settled=$((settled + 2))
      ui_dump || continue
      _on_home && return 0
      # Still on the pad and no longer mid-animation: this attempt failed.
      _on_lock_screen && [ "$settled" -ge 6 ] && break
    done
    [ "$attempt" = "1" ] || break
    log "  PIN did not take — relaunching for a clean pad"
    force_stop
    launch
    sleep 4
  done

  fail "could not unlock with the dev PIN after two attempts — the app is still
       on the PIN screen. Check DEV_PIN (currently ${DEV_PIN}) matches how this
       device was provisioned."
}

airplane_on() {
  log "airplane mode ON"
  _adb shell cmd connectivity airplane-mode enable >/dev/null
}

airplane_off() {
  log "airplane mode OFF"
  _adb shell cmd connectivity airplane-mode disable >/dev/null
}

force_stop() {
  log "force-stop (the OEM task-killer case)"
  _adb shell am force-stop "$APP_ID"
  sleep 2
}

reboot_and_wait() {
  log "reboot (the flat-battery case)"
  _adb reboot
  _adb wait-for-device
  # adb reconnects long before the launcher works; sys.boot_completed is the
  # honest signal.
  until [ "$(_adb shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')" = "1" ]; do
    sleep 3
  done
  sleep 5
  _adb shell input keyevent 82 >/dev/null 2>&1 || true
  dismiss_system_dialogs
  log "boot completed"
}

# Clears whatever the system has put in front of the app.
#
# **The USB dialog is the one that matters.** Every reboot with a cable attached
# raises "Phone is charging. Would you like to transfer files? / File transfer /
# Android Auto / Cancel", and it takes focus. Observed 2026-08-06: the app was on
# its splash at t+10s, the dialog was on top at t+20s, and by t+35s the app was
# gone from the launcher entirely — which reached the scenarios as "something
# else has the screen — the app is not focused" and, later, as an app that would
# not start. A reboot is the harness's own recovery step, so the harness raises
# this dialog on itself and then blames the app for it.
dismiss_system_dialogs() {
  _adb shell am broadcast -a android.intent.action.CLOSE_SYSTEM_DIALOGS >/dev/null 2>&1 || true
  _adb shell input keyevent KEYCODE_BACK >/dev/null 2>&1 || true
  # Charging-only, so the dialog has nothing to ask about on the next reboot.
  _adb shell svc usb setFunctions >/dev/null 2>&1 || true
  sleep 1
}

# Cold start in milliseconds.
#
# Compare against M-NFR-002's 3 s budget only for a **release** build: a debug
# APK carries the VM in JIT mode and reads 2–4× slower (8.1 s vs 2.2 s on the
# API-35 AVD), so a debug number is a trend line, not a verdict.
#
# THIS USED TO RETURN AN EMPTY STRING ON THE FLEET'S OWN HANDSET, silently
# (found 2026-08-04, BUILD_PLAN 12.2). It parsed `TotalTime` out of
# `am start -W`, and the Infinix X6837 prints no `TotalTime` at all — Transsion
# ships `TranActivityTaskManager` in place of the framework's, with output of
# `Status/LaunchState/Activity/WaitTime` and nothing else. It also emits no
# `Displayed …: +1s234ms` line, so the other usual measurement is gone too. The
# caller in `run.sh` logs the result inside a sentence, so every run on this
# handset has been printing "cold start:  ms" and reading as if a number were
# there.
#
# So the timing is taken **on the device**, around a poll for the app's window
# becoming the focused one:
#
#   * on-device `date +%s%N` at both ends, so no adb round trip (~30–80 ms each)
#     lands inside the measurement;
#   * `dumpsys window`'s `mCurrentFocus`, which is OEM-independent in a way that
#     the launch-time log lines are not.
#
# What it measures, stated because it is not quite what `TotalTime` measured:
# **time from the start request to the app's window taking focus**, which is a
# close proxy for first frame and a slight *under*-estimate of "usable" — the
# Flutter splash owns the window before the first Dart frame paints. Good enough
# for a 3 s budget, and honest about which side of it errs.
#
# Prints nothing and returns 1 if the window never takes focus, rather than
# printing an empty string that reads as a measurement.
cold_start_ms() {
  local timeout_ms="${1:-15000}"
  _adb shell am force-stop "$APP_ID" >/dev/null 2>&1 || true
  sleep 1
  # shellcheck disable=SC2016
  local out
  out=$(_adb shell "
    start=\$(date +%s%N)
    am start -n $APP_ID/$MAIN_ACTIVITY >/dev/null 2>&1
    while :; do
      if dumpsys window 2>/dev/null | grep -q \"mCurrentFocus.*$APP_ID\"; then
        end=\$(date +%s%N)
        echo \$(( (end - start) / 1000000 ))
        exit 0
      fi
      now=\$(date +%s%N)
      if [ \$(( (now - start) / 1000000 )) -gt $timeout_ms ]; then
        exit 1
      fi
    done
  " 2>/dev/null | tr -d '\r' | tr -dc '0-9')
  if [ -z "$out" ]; then
    return 1
  fi
  printf '%s\n' "$out"
}

# ------------------------------------------------- MOB-04 capture (shared)

# Waits for a GPS fix good enough to offer "Use this position", then accepts it.
#
# Bounded, and non-fatal when no fix arrives: indoors in airplane mode there will
# not be one, and MOB-04's geo field does **not** block Submit — measured
# 2026-08-05, captures complete without it. Already-saved counts as done, so a
# resumed draft does not re-take a position.
accept_position() {
  local i
  for (( i=0; i<4; i++ )); do
    if ui_dump; then
      if [ -n "$(ui_find 'Position saved')" ]; then return 0; fi
      if [ -n "$(ui_find 'Use this position')" ]; then
        ui_tap_text "Use this position"
        if ui_dump && [ -n "$(ui_find 'Position saved')" ]; then
          log "position saved"
          return 0
        fi
      fi
    fi
    sleep 5
  done
  log "no GPS fix to accept (expected indoors; geo does not block Submit)"
  return 0
}

# One complete MOB-04 community capture, from the grid to Send.
#
#   capture_mob04 "Settlement name" ["security situation"]
#
# **THIS LIVES HERE BECAUSE THREE SCENARIOS HAD THEIR OWN COPY AND ONLY ONE GOT
# FIXED.** `run.sh`, `sync.sh` and `soak.sh` each drove this form inline. When the
# published document turned out to require a **Settlement picker** — a reference
# field beside the settlement-name text box — the fix went into `soak.sh` and the
# other two went on failing with `'Send' never appeared`, over a form that looks
# completely filled in. Exactly the lesson `ui_screen`'s duplicate dump parser
# taught in Phase 11: two copies of a thing means the fix lands in one of them.
#
# What the callers were each getting wrong, now in one place:
#
#   * the **Settlement picker** is required and is not the settlement-name box;
#   * `ui_hide_keyboard` before any low tap — `disable_soft_keyboard` cannot
#     remove the IME on an Infinix, so a tap near the bottom hits a key instead,
#     which is where the phantom `Stable` -> `Stablev` -> `Stablevv` came from;
#   * the GPS position needs **accepting**, and waiting for a fix that is not
#     coming is just slow.
#
# Requires `discover_geo` to have run (DUR_STATE/LGA/WARD/SETTLEMENT).
capture_mob04() {
  # $2 is now an option LABEL, not free text: security situation became a tile
  # group on 2026-08-07 and the payload carries its code. Anything not on the
  # tiles will simply not be found.
  local name="$1" security="${2:-Stable}"

  ui_tap_text "Community Mapping"
  ui_tap_text "Community profile"

  # Searched, not scrolled: 37 states do not fit on a screen, and only what is on
  # screen appears in a uiautomator dump (see ui_pick_option).
  ui_pick_option "State" "$DUR_STATE"
  ui_pick_option "LGA" "$DUR_LGA"
  ui_pick_option "Ward" "$DUR_WARD"
  if [ -n "${DUR_SETTLEMENT:-}" ]; then
    ui_pick_option "Settlement" "$DUR_SETTLEMENT"
  else
    log "WARNING: no settlement known — MOB-04 requires one and Done will refuse"
  fi

  # Text boxes are addressed by position from a known end of the form, because a
  # text box reaches the dump with no name of its own (Flutter maps a field's
  # label to Android hintText, which the XML has no column for).
  ui_scroll_top
  ui_type_into 0 "$name"
  # Revealed, not scrolled-to-the-end: the tiles sit mid-form.
  ui_reveal "Hard to reach"
  ui_tap_text "Hard to reach"
  # Tapped, not typed. This was `ui_scroll_bottom; ui_type_into 0 "$security"`,
  # and when the field became a tile group that call did not fail — it found
  # whatever text box was now last (estimated population) and typed "Stable" into
  # it, which is the exact failure the ui_fill comments above were written about.
  # A label anchor has no such silent neighbour: it is found or the run stops.
  ui_reveal "$security"
  ui_tap_text "$security"
  ui_hide_keyboard
  accept_position
  ui_hide_keyboard
  ui_reveal "Done"
  ui_tap_text "Done"
  ui_tap_text "Send"

  # A duplicate warning is a legitimate outcome on a re-run; the guard warns and
  # never blocks, so carry on through it.
  if ui_dump && [ -n "$(ui_find 'may already be mapped')" ]; then
    log "duplicate warning shown — continuing (the guard warns, never blocks)"
    ui_tap_text "Continue anyway"
  fi
}

# --------------------------------------------------- instance discovery


# The geo chain to capture in is **discovered, not hardcoded**.
#
# MOB-04 needs a ward, and which wards exist is a property of whatever the
# instance was seeded with — `seed_geo` loads all 37 states and 774 LGAs but
# wards come from a separate import, so on a demo instance exactly one ward may
# exist, under an LGA nobody would guess. Hardcoding "Kano → Rano" made this
# script pass on one dataset and fail confusingly on every other.
#
# So: ask the server which state/LGA actually has a ward, and drive the UI with
# that. Overridable with DUR_STATE / DUR_LGA / DUR_WARD when a run needs a
# specific place.
discover_geo() {
  [ -n "${DUR_STATE:-}" ] && [ -n "${DUR_LGA:-}" ] && return 0
  log "asking $HOST_INSTANCE_URL which geo chain has wards"
  local token chain body status attempt=0

  # The instance throttles /auth/token, and provisioning has usually just used
  # up the allowance. A 429 here is a rate limit, not a broken backend — so it
  # is waited out and named, rather than surfacing as a JSON parse error.
  while :; do
    body=$(curl -s -w '\n%{http_code}' -X POST "$HOST_INSTANCE_URL/api/v1/auth/token" \
      -H 'Content-Type: application/json' \
      -d "{\"email\":\"$DEV_EMAIL\",\"password\":\"$DEV_PASSWORD\",\"device_id\":\"geo-probe\"}")
    status=$(printf '%s' "$body" | tail -n1)
    [ "$status" = "200" ] && break
    attempt=$((attempt + 1))
    [ "$attempt" -ge 6 ] && fail "sign-in to $HOST_INSTANCE_URL failed with HTTP $status after $attempt tries"
    if [ "$status" = "429" ]; then
      log "rate-limited by /auth/token (HTTP 429) — waiting 30 s"
      sleep 30
    else
      log "sign-in returned HTTP $status — retrying in 5 s"
      sleep 5
    fi
  done
  token=$(printf '%s' "$body" | sed '$d' \
    | python3 -c 'import sys,json; print(json.load(sys.stdin)["data"]["access"])')

  # The reference JSON goes to a file, not a pipe: `python3 - <<'PY'` already
  # uses stdin for the program text, so a piped payload would be read as part
  # of the script and `json.load(sys.stdin)` would find nothing.
  local ref="${TMPDIR:-/tmp}/commr_reference.json"
  curl -sf "$HOST_INSTANCE_URL/api/v1/sync/reference" \
    -H "Authorization: Bearer $token" -o "$ref" \
    || fail "could not read the reference stream from $HOST_INSTANCE_URL"

  # **A ward is not enough — MOB-04 requires a SETTLEMENT too**, and it is a
  # picker rather than a text box (the settlement *name* box beside it is a
  # different field). A chain whose ward has no settlements leaves that picker on
  # "Tap to choose", `Done` refuses, and the run fails on a screen that looks
  # perfectly filled in. That cost a whole diagnosis on 2026-08-04, and the dev
  # instance turned out to hold **zero settlements** — the picker opened on
  # "Nothing matches your search".
  #
  # So prefer a ward that has one, and say so plainly when none does. Same lesson
  # as this function's own existence, one level deeper: hardcoding "Kano → Rano"
  # made the script pass on one dataset; assuming a ward is a complete chain makes
  # it pass on one *seed*.
  chain=$(python3 - "$ref" <<'PY'
import json, sys

items = json.load(open(sys.argv[1], encoding="utf-8"))["data"]["items"]
lgas = {i["id"]: i for i in items if i["kind"] == "lga"}
states = {i["id"]: i for i in items if i["kind"] == "state"}
settlements = {}
for s in (i for i in items if i["kind"] == "settlement"):
    settlements.setdefault(s.get("ward"), []).append(s)

def emit(ward, settlement):
    lga = lgas.get(ward.get("lga"))
    state = states.get(lga.get("state")) if lga else None
    if not (lga and state):
        return False
    print(state["name_en"], lga["name_en"], ward["name_en"],
          settlement["name_en"] if settlement else "", sep="\t")
    return True

wards = [i for i in items if i["kind"] == "ward"]
# A ward WITH settlements first; fall back to any ward so the failure lands on
# the real screen with a real message rather than here.
for ward in wards:
    kids = settlements.get(ward["id"])
    if kids and emit(ward, sorted(kids, key=lambda s: s.get("name_en") or "")[0]):
        sys.exit(0)
for ward in wards:
    if emit(ward, None):
        sys.exit(0)
PY
)
  [ -n "$chain" ] || fail "the instance has no wards — MOB-04 cannot be captured (run the refdata ward import)"
  IFS=$'\t' read -r DUR_STATE DUR_LGA DUR_WARD DUR_SETTLEMENT <<<"$chain"
  if [ -z "${DUR_SETTLEMENT:-}" ]; then
    log "WARNING: no ward on this instance has a settlement, and MOB-04 requires one."
    log "         Seed some (refdata.Settlement) or the community profile cannot be completed."
  fi
  log "geo chain: $DUR_STATE → $DUR_LGA → $DUR_WARD → ${DUR_SETTLEMENT:-(no settlement)}"
}
