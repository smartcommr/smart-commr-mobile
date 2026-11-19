#!/usr/bin/env bash
# Build the release APKs and name them after the version they contain.
#
#   bash tool/build_release.sh                    # per-ABI + universal
#   bash tool/build_release.sh --no-universal     # per-ABI only (faster)
#
# Output: build/app/outputs/release-apks/smart_commr-<version>-<abi>-release.apk
#
# Why this exists rather than a Gradle rename: `flutter build apk` looks for the
# exact filenames `listApkPaths()` predicts and calls `_exitWithExpectedFileNotFound`
# when one is missing — there is no glob fallback for an app project. Renaming
# AGP's output (or flutter-apk's copies) therefore breaks `flutter build apk`,
# `flutter run` and `tool/durability/adb_lib.sh`, which builds
# `app-$(device_abi)-release.apk` by name. So Flutter's names stay exactly as
# they are and the versioned artifacts are COPIES beside them.
#
# Why name them at all: two builds of different code both called
# `app-arm64-v8a-release.apk` are indistinguishable once they leave this
# directory, and "which revision is actually installed" has cost this project
# real time more than once (BUILD_PLAN phases 7 and 12). The version belongs in
# the filename, where it survives being emailed.
set -euo pipefail
cd "$(dirname "$0")/.."

# Everything that is not ours is forwarded to `flutter build` verbatim, so a real
# deployment build passes its --dart-defines through here rather than around it:
#
#   bash tool/build_release.sh --dart-define=INSTANCE_URL=https://commr.myorg.ng
UNIVERSAL=1
PASSTHROUGH=()
for arg in "$@"; do
  if [ "$arg" = "--no-universal" ]; then UNIVERSAL=0; else PASSTHROUGH+=("$arg"); fi
done

log() { printf '\033[1m[release]\033[0m %s\n' "$*"; }
fail() { printf '\033[31m[release] FAIL:\033[0m %s\n' "$*" >&2; exit 1; }
# Without this a `set -e` abort mid-script is silent — the first version of this
# script died on a SIGPIPE inside the copy loop, printed nothing, and returned
# 141 to a caller that was reading through `tail`, which reports its own status.
trap 'fail "aborted at line $LINENO"' ERR

# The version is read from pubspec, which is the one place it is declared —
# `BuildConfig.appVersion` mirrors it and `test/core/build_config_test.dart`
# fails when the two drift, so this cannot quietly disagree with the About screen.
VERSION=$(awk '/^version:/{print $2; exit}' pubspec.yaml)
[ -n "$VERSION" ] || fail "no version: line in pubspec.yaml"
NAME_VERSION="${VERSION%%+*}"          # 1.0.3+103 -> 1.0.3
BUILD_NUMBER="${VERSION##*+}"          # 1.0.3+103 -> 103
log "pubspec version: $VERSION (name $NAME_VERSION, build $BUILD_NUMBER)"

OUT="build/app/outputs/release-apks"
SRC="build/app/outputs/flutter-apk"
rm -rf "$OUT"; mkdir -p "$OUT"

# The build's own log is kept, not discarded: a failure has to be readable.
# Only the KGP deprecation notice every plugin prints is filtered, and only from
# the summary — the full log stays on disk.
BUILD_LOG=$(mktemp -t commr_release)
quiet_build() {
  if ! flutter build apk --release "$@" >"$BUILD_LOG" 2>&1; then
    grep -viE 'KGP|migrate-to-built-in-kotlin|plugin author' "$BUILD_LOG" | tail -30
    fail "flutter build apk $* failed (full log: $BUILD_LOG)"
  fi
}

log "building per-ABI release APKs"
quiet_build --split-per-abi ${PASSTHROUGH+"${PASSTHROUGH[@]}"}
if [ "$UNIVERSAL" = "1" ]; then
  log "building the universal release APK"
  quiet_build ${PASSTHROUGH+"${PASSTHROUGH[@]}"}
fi

# aapt2 reads the version out of the artifact itself. Trusting the build log
# would only prove what Gradle was asked for, not what it produced.
AAPT=$(ls "${ANDROID_HOME:-$HOME/Library/Android/sdk}"/build-tools/*/aapt2 2>/dev/null | sort -V | tail -1)
[ -x "$AAPT" ] || fail "aapt2 not found — set ANDROID_HOME"

sources=("$SRC"/app-*-release.apk)
# Only when this run actually built it. `flutter build apk` leaves the universal
# APK in place, so a --no-universal run would otherwise pick up the previous
# version's file and copy it out under this version's name — the very confusion
# this script exists to prevent. (The version check below does catch it, but
# failing the build over an artifact nobody asked for is not the right answer.)
[ "$UNIVERSAL" = "1" ] && sources+=("$SRC/app-release.apk")

copied=0
for src in "${sources[@]}"; do
  [ -f "$src" ] || continue
  base=$(basename "$src" .apk)                       # app-arm64-v8a-release
  abi=${base#app-}; abi=${abi%-release}              # arm64-v8a, or "app" for universal
  [ "$base" = "app-release" ] && abi="universal"

  # NOT `aapt2 ... | head -1`: head closes the pipe, aapt2 dies of SIGPIPE, and
  # `pipefail` turns that into a `set -e` abort. Read it all, then take line one.
  badging=$("$AAPT" dump badging "$src" 2>/dev/null)
  badging=${badging%%$'\n'*}
  got_name=$(printf '%s' "$badging" | sed -n "s/.*versionName='\([^']*\)'.*/\1/p")
  got_code=$(printf '%s' "$badging" | sed -n "s/.*versionCode='\([^']*\)'.*/\1/p")
  [ -n "$got_name" ] || fail "could not read a version out of $base"

  # The artifact must carry the version its filename is about to claim.
  # A stale APK left in flutter-apk from an earlier build is otherwise copied
  # out under the new version's name, which is the exact confusion this script
  # exists to prevent.
  [ "$got_name" = "$NAME_VERSION" ] || \
    fail "$base carries versionName $got_name, expected $NAME_VERSION (stale artifact?)"

  dest="$OUT/smart_commr-${NAME_VERSION}-${abi}-release.apk"
  cp "$src" "$dest"
  printf '  %-46s %6.1f MiB  versionCode=%s\n' \
    "$(basename "$dest")" "$(echo "$(stat -f%z "$dest")/1048576" | bc -l)" "$got_code"
  copied=$((copied + 1))
done

[ "$copied" -gt 0 ] || fail "no release APKs found in $SRC"
log "$copied artifact(s) in $OUT"
