# Deploying the Android app — build, sign, provision a fleet

BUILD_PLAN task 12.7 (M-NFR-003). For whoever puts this app on handsets: a
programme's IT lead, or a supervisor with a laptop and a cable.

SMART CoMM-R is self-hosted. **Every organization builds its own APK against its
own Platform instance** (SAD P-ADR-002), so this is a build guide, not a
download link.

---

## 1. Build it

```bash
flutter pub get
dart run build_runner build --delete-conflicting-outputs
flutter gen-l10n

flutter build apk --release --split-per-abi \
  --dart-define=INSTANCE_URL=https://commr.myorg.ng \
  --dart-define=ALLOW_SERVER_OVERRIDE=false
```

Three APKs land in `build/app/outputs/flutter-apk/`. **Install one, matching the
handset** — `arm64-v8a` for anything current, `armeabi-v7a` for older or cheaper
phones. The fat `app-release.apk` carries all three and is roughly three times
the download for no benefit.

Sizes at Phase 12: 22.8 MiB (armeabi-v7a), 26.5 MiB (arm64-v8a), 28.5 MiB
(x86_64).

### Naming what you built

Flutter's filenames say nothing about the version, so two builds of different
code are both `app-arm64-v8a-release.apk` and are indistinguishable the moment
they leave that directory. Use the wrapper instead of calling `flutter build`
directly when the artifact is going anywhere:

```bash
bash tool/build_release.sh                 # per-ABI + universal
bash tool/build_release.sh --no-universal  # per-ABI only, faster
```

It leaves Flutter's own output exactly where it is — `flutter build apk` fails
outright if those filenames change, and `tool/durability/adb_lib.sh` installs by
them — and writes **copies** to `build/app/outputs/release-apks/`:

```
smart_commr-1.0.3-arm64-v8a-release.apk
smart_commr-1.0.3-armeabi-v7a-release.apk
smart_commr-1.0.3-x86_64-release.apk
smart_commr-1.0.3-universal-release.apk
```

The version in the name is read back out of each APK with `aapt2`, not taken
from the pubspec, and the build fails if they disagree — otherwise a stale
artifact left over from an earlier build gets copied out under the new version's
name, which is the confusion this is here to prevent.

Pass `--dart-define`s through as usual: they are forwarded to both builds.

### The `--dart-define`s worth knowing

| Define | Effect |
|---|---|
| `INSTANCE_URL` | Presets the instance; first run then skips the server-setup screen |
| `ALLOW_SERVER_OVERRIDE=false` | Locks the URL. Use it for a managed fleet |
| `CERT_SHA256_PINS=<hex>[,<hex>]` | Optional certificate pinning — **read `docs/SECURITY_POSTURE.md` §2 first**, it breaks on renewal |
| `APP_LOCK_IDLE_SECONDS` | Auto-lock idle threshold (default 300) |

There is no longer a screenshot property. `FLAG_SECURE` was removed outright on
2026-08-13, so **every** build can be screenshotted, filmed and `screencap`-ed —
including the ones your field workers carry. What that gives up is set out in
`docs/SECURITY_POSTURE.md` §1; if your deployment needs the recents-thumbnail and
screenshot protection back, that section says how.

**Use `https`.** An `http` instance URL works, and the app will warn about it on
the setup screen, because Android's cleartext protection does not apply to this
app's traffic — see `docs/SECURITY_POSTURE.md` §2. `http` is for local
development only.

## 2. Sign it

The repository builds with **debug keys** so `flutter run --release` works out of
the box. That is not something to hand to a fleet: debug-signed builds cannot be
updated by a differently-signed release later, so the first real release would
require uninstalling the app — **and uninstalling takes the encrypted store with
it, including any captures that have not synced.**

Create a keystore once, keep it somewhere it cannot be lost (losing it means no
handset can ever be updated in place):

```bash
keytool -genkey -v -keystore ~/commr-release.jks \
  -keyalg RSA -keysize 2048 -validity 10000 -alias commr
```

Then `android/key.properties` (git-ignored — check before committing):

```properties
storeFile=/absolute/path/to/commr-release.jks
storePassword=…
keyPassword=…
keyAlias=commr
```

and point the release `signingConfig` in `android/app/build.gradle.kts` at it,
replacing `signingConfigs.getByName("debug")`.

> Keep `build/app/outputs/mapping/release/mapping.txt` with every APK you hand
> out. R8 rewrites stack traces, so a crash report from the field is unreadable
> without the mapping for that exact build.

## 3. Provision a handset

Per device, once. Roughly ten minutes including the first sync.

1. **Install.** `adb install -r app-arm64-v8a-release.apk`, or sideload the file.
2. **Connect to the internet.** First sign-in is the app's *only* online-required
   moment (FR-M-001). Everything after it works offline forever.
3. **Sign in** with the worker's own Platform credentials. Not a shared account —
   captures are attributed, and a shared login makes the audit trail useless.
4. **Set a PIN.** Four digits, the worker's own. Offer the fingerprint toggle if
   the handset has a reader.
5. **Let the first sync finish.** The gate pulls projects, geography, communities,
   reference data, form documents and the organization profile. It shows what it
   is doing; do not skip it — a handset that reaches the grid with an empty
   community mirror has a blank picker in seven tools.
6. **Choose the project.** Tap the chip on the capture grid. **Do this before the
   first capture**: a record is stamped with whatever project was active when its
   *draft* was created, and a capture made with none is harder to find later.
7. **Grant permissions when asked** — location (geotagging at submission moments
   only) and camera (attendance sheets). Both are asked in context, not up front.
8. **Check it.** Settings → About shows the version; write it down for the pilot
   log. Settings → Sync detail shows every stream's freshness.

### For many handsets

`bash tool/durability/provision.sh` does steps 1–6 over adb and is repeatable —
it was built for the test rig but works for a bench of phones. It needs
`DEV_EMAIL` / `DEV_PASSWORD` / `DEV_PIN`, so use it with **per-worker
credentials**, one invocation each, not one shared login.

## 4. Hand it over

* The worker needs `docs/USAGE_GUIDE_FIELD_WORKER.md`; supervisors need
  `docs/USAGE_GUIDE_SUPERVISOR.md`.
* Tell them the one thing that is not obvious: **captures are saved the moment
  they are made, and sent later on their own.** Every support call about "did it
  go?" is answered by the chip on the Communities list and by Settings → Sync
  detail.
* If a handset is lost, the server can order a wipe; the app obeys it on next
  contact. A phone that never reconnects is never wiped — which is why the store
  is encrypted and why the PIN matters.

## 5. Updating later

Build a new APK and `adb install -r` over the top. App data survives, including
queued captures — provided the new build is **signed with the same key** as the
one on the handset. If it is not, Android refuses the install, and the only way
forward is an uninstall, which destroys unsynced work. This is the entire reason
§2 is not optional.

There is no code-push and no auto-update: Shorebird was declined in Phase 12.6
(a paid hosted service the app would phone home to, against both the ban on
SDKs that phone home and the per-organization self-hosting model). What the app
does instead is tell a worker when it has fallen behind — a form whose document
needs a newer app renders *"This form needs a newer app — ask your supervisor to
update SMART CoMM-R"* rather than failing obscurely. Watch for that message; it
is the fleet's upgrade signal, and it is driven by what the server publishes
rather than by a version number anyone has to track.
