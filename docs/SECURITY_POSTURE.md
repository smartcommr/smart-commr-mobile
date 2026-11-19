# Security posture — SMART CoMM-R mobile

BUILD_PLAN task 12.5 (M-NFR-005, SAD §2). Written for two readers: someone
deciding whether to deploy this app to a fleet, and whoever maintains it next.

This is not a list of features. It is what the app protects, what it does not,
and — the part that is usually missing — **which protections come from the
platform and are therefore not as automatic as they look.**

---

## 1. What is on the handset, and what guards it

| Data | Where | Guard |
|---|---|---|
| Captures, drafts, mirrors, outbox | SQLite via drift | **SQLCipher**, key in the Android keystore |
| Attendance photographs | app-private files, `-rw-------` | encrypted at rest by `MediaVault`, named by plaintext sha256 |
| Access / refresh tokens | `flutter_secure_storage` | keystore |
| PIN | never stored | PBKDF2-HMAC-SHA256 verifier (30 000 rounds, per-install salt) |
| Backup of key material | encrypted blob | wrapped with a KEK derived from the PIN (Phase 2.3) |
| Instance URL, locale, filters | `shared_preferences` | none — configuration, not secrets |

The app lock is a PIN with optional fingerprint, auto-locking after idle and
after time in the background.

### `FLAG_SECURE` is NOT set — removed 2026-08-13

It was set on every build until then, and the `-PallowScreenshots=true` escape
hatch that lifted it is gone with it. Removed at Salim's instruction; recorded
here rather than quietly dropped, because a security document that overstates
what is in place is worse than one that admits a gap.

**What this costs, stated plainly.** Every screen — household answers, names,
phone numbers, a community's GPS position — is now:

* visible in the **recents-screen thumbnail**, which the OS renders whenever the
  worker switches apps, and which survives on screen after the app auto-locks;
* **screenshottable** by the person holding the phone, and therefore shareable
  over WhatsApp with two taps;
* **capturable by other software on the device** — any app granted screen capture
  or an accessibility service can read these screens while they are displayed.

The PIN, the idle lock and the encryption at rest are untouched and still cover a
phone that is picked up while locked. What is no longer covered is a phone that
is *unlocked and in use*, which on a shared or supervised handset is a real part
of the day.

**What it buys.** Screenshots, screen recordings and `adb shell screencap` all
work now, on every build. Bug reports can carry a picture, demos can be filmed,
and on-device diagnosis no longer depends on `uiautomator dump` — which could not
see text-field labels or overflow warnings at all.

Restoring it is one line in `MainActivity.kt`
(`window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)`); the comment there
says what to put back.

**Analytics and crash SDKs are banned outright.** No Firebase, no Sentry, nothing
that phones home. The replacement is a local diagnostics buffer the worker
chooses to hand over (§3).

**Backups are off** (`android:allowBackup="false"`). That attribute defaults to
*true*, so its absence — not its presence — is the dangerous state, and a test
(`test/core/no_pii_in_logs_test.dart`) fails the build if it disappears. Without
it the encrypted store, the media vault and preferences are all eligible for
Android cloud backup and for `adb backup`.

---

## 2. The transport, and one thing the platform does NOT do for you

Sync is HTTPS to one self-hosted Platform instance. Certificates are validated
against the platform trust store.

> **Android's cleartext-traffic protection does not apply to this app's own
> traffic.** `targetSdk` is 36, where cleartext HTTP is denied by default and no
> `usesCleartextTraffic` attribute is set — and it makes no difference, because
> `dart:io`'s sockets do not consult Android's `NetworkSecurityPolicy` at all.
> The protection covers WebViews and Java-stack networking. It does not cover
> Dart. A handset pointed at `http://…` will sync household data in plaintext and
> the platform will stay silent about it.

Two consequences, both acted on:

* `ServerConfig.normalize` sends a **bare domain to `https`**, so the common path
  is encrypted without anyone choosing it.
* Typing an `http://` address raises a **plain-language advisory on the setup
  screen**. It does not block: `http` is deliberately still accepted so a pilot
  can point at a local test instance, and a first-run screen that refused
  outright would break the project's own development setup.

`http` support is therefore a **development affordance, not a deployment
option.** A fleet build should always carry an `https` `INSTANCE_URL`.

### Certificate pinning (optional, off by default)

`--dart-define=CERT_SHA256_PINS=<hex>[,<hex>]` pins the leaf certificate of the
instance host. See `lib/core/network/cert_pinning.dart` for the full reasoning;
the four things worth knowing before switching it on:

1. It is wired to dio's `validateCertificate`, which runs **after** chain
   validation. Pinning can only narrow trust — it cannot be used, by accident, to
   accept a certificate the platform rejected. (`badCertificateCallback`, the hook
   pinning is usually implemented with, is the one that *can* widen trust.)
2. It pins the **leaf**, because Dart's `X509Certificate` exposes no public key.
   So **a pin breaks on renewal** — four planned outages a year on a 90-day
   certificate, landing on handsets that cannot be rebuilt quickly.
3. **Configure more than one pin.** The current certificate and its replacement
   together is the whole mitigation for (2).
4. It is **scoped to the instance host**. Media uploads go to a presigned
   object-storage URL, often another host with another certificate; an unscoped
   pin would refuse every photograph upload, and the symptom would not be an
   error a worker sees — it would be attendance sheets that quietly never leave.

Off by default because a self-hosted app has no certificate its authors could pin
for it, and because (2) is a real operational cost that only the deploying
organization can weigh.

---

## 3. Diagnostics: measurements, not data

`DiagLog` is a 400-entry ring buffer inside the encrypted store. The contract
with every caller is that a detail value carries **measurements, not content** —
counts, durations, HTTP statuses, error codes, stream names. Debug builds assert
on anything else; release builds do not, which is why the tests beside it are
what make the rule real rather than aspirational.

Nothing is transmitted on its own. A worker can send the bundle deliberately, and
**the copy button shows exactly what would be sent** — there is no second channel
whose contents differ from what they can read.

**Nothing in `lib/` writes to the device log.** This is enforced, not just true:
`debugPrint` reads like a debug-only call and is not — it prints in release
builds, reaching `adb logcat` on a shipped phone, where any process holding
`READ_LOGS` can read it. The way Phase 5's sync defect was finally diagnosed was
tagged `debugPrint`s carrying queue contents and record ids; the right tool for
that afternoon, and a data leak if one had been left behind.

---

## 4. Permissions, and one that was removed

`INTERNET`, `ACCESS_FINE_LOCATION` / `ACCESS_COARSE_LOCATION` (submission-moment
geotagging only — no tracking), `CAMERA`, `POST_NOTIFICATIONS`.

`RECORD_AUDIO` was declared from Phase 9 and **removed in Phase 11**: nothing
ever asked for the microphone. A dangerous permission a worker can read on the
install screen, with no feature behind it, is a cost with no benefit. It goes back
in the same commit as a recorder, not before.

---

## 5. Dependency licences

Organizations self-host and rebuild this app, so they inherit the licence of
everything compiled into it. `tool/licence_audit.py` runs in CI and fails on
anything non-permissive in the **shipping closure** (build/test tooling is
reported, never fatal — it is not in the APK).

Current state: 112 packages ship, all BSD-3-Clause, MIT or Apache-2.0 — **with
two exemptions carrying evidence**. `connectivity_plus → nm → dbus` brings
MPL-2.0 into the dependency graph, and both are absent from the release snapshot
because they are reached only from the Linux implementation. That was *measured*
against a built APK rather than reasoned about, and the reasoning matters:

> The generated `dart_plugin_registrant.dart` is one file for every platform and
> reaches the Linux plugin through a **runtime** `if (Platform.isLinux)`, not a
> compile-time constant. So "tree-shaking drops it" is a claim about the AOT
> compiler, not an obvious consequence of the code.

The check, re-runnable:

```bash
unzip -o build/app/outputs/flutter-apk/app-arm64-v8a-release.apk lib/arm64-v8a/libapp.so
strings -a lib/arm64-v8a/libapp.so | grep -c org.freedesktop.NetworkManager   # 0
strings -a lib/arm64-v8a/libapp.so | grep -c sync_run_started                 # 1 — control
```

The control is the point: it proves the search works on that binary, so the zero
means something. Absence of a string is strong evidence, not proof.

**A Linux build of this app would carry MPL-2.0 code**, and that is fine rather
than hidden: MPL-2.0 is file-level copyleft, the obligation is to publish
modifications to those files, and this project modifies neither.

Worth recording because it corrects the record: Phase 11.2b declined
`battery_plus` partly on the grounds that MPL-2.0 "would be the only
non-permissive licence that would be in the tree". **It was already in the tree.**
The decision stands on its own — three packages for one boolean, replaced by ~15
lines of Kotlin — but the stated reason was out of date, and nothing would have
noticed without the audit.

---

## 6. What this app does not do

* **No outward data path other than sync.** Share-as-image for the problem tree
  was dropped rather than deferred (Phase 8) partly for this reason.
* **No remote attestation, no MDM integration, no device inventory.** A lost
  handset is handled by the server ordering a wipe, which the app obeys on next
  contact — so a phone that never reconnects is never wiped. That is the accepted
  limit of an offline-first design, and the encryption at rest is what covers it.
* **No protection against a rooted device.** An attacker with root and the
  unlocked handset has the keystore. The PIN and the encryption at rest raise the
  cost of casual access — a phone left on a desk, a shared handset, a thief —
  which is the threat a field programme actually meets. `FLAG_SECURE` used to be
  the third leg of that and is no longer set (see above), so an *unlocked* phone
  in someone else's hands now gives up whatever is on screen.
* **No audit of the native code inside plugins.** The licence audit reads the
  Dart package's licence file; a plugin's bundled `.aar` is a separate artifact.

---

## 7. Open, and deliberately

* **No first-language Hausa review has been done** (task 12.3). Not a
  confidentiality issue, but a real one: a worker who half-understands a warning
  is not warned. `docs/l10n/README.md` has the state of it.
* **The diagnostics endpoint does not exist server-side.** The app posts to the
  route it needs and says so plainly on a 404, keeping the log on the phone.
