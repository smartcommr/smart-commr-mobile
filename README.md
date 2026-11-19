# SMART CoMM-R Mobile

**Offline-first Android field-capture app** for eHealth Africa's CoMM-R framework (Community Mobilization, Monitoring & Reporting). Built with Flutter for CSO field workers and supervisors.

> **The design mantra — every screen must answer it:**
> *Will this work for a woman with secondary-school education, walking between compounds in 38-degree heat, with no signal, holding her phone in one hand and a child's vaccination card in the other?*

Practically, that means: offline is the default state, never an error state. One decision per screen. Targets you can hit without looking. Text you can read in direct sun. Hausa and English, switchable in one tap. Nothing is ever lost — every answer is saved the moment it's given.

---

## What this app does

Field workers execute the CoMM-R field tools entirely offline — community mapping, stakeholder mapping, resource mapping, needs assessment and prioritization, problem tree/analysis, supervision visits, attendance, activity tracking, and campaign execution capture (house-to-house tally, revisit tracking). Supervisors additionally screen mobilizers. Everything captured lands in an **encrypted local store first**, queues in an **outbox**, and syncs **exactly once** when connectivity appears. Review outcomes flow back the same channel.

The governing documents live with the programme:

| Document | Governs |
|---|---|
| Holistic Software Architecture (SAD v1.0) | Layering, sync protocol, security, deployment |
| SRD-M / FRD-M v1.1 | Mobile requirements & use-case flows (`M-…`, `FR-M-…` IDs) |
| Reporting Addendum v1.0 | REP-06 / REP-07 mobile capture tools |
| `assets/seed/commr_option_lists_seed.json` | Fixed option lists (seed) |

## Architecture in one paragraph

Strict layers (SAD §6.3): **Presentation** (Flutter widgets, one BLoC per workflow) → **Domain** (pure-Dart use cases) → **Data** (repositories: *reads local, writes local, always*) → **SQLCipher-encrypted SQLite** (drift). A background **sync engine** (WorkManager isolate) is the *only* component that ever touches the network: it drains the outbox in idempotent batches (≤ 200 records, `Idempotency-Key = device_id + batch_no`) and pulls three cursored delta streams (schemas, reference data, inbox). The UI never issues an HTTP request, never shows a "you are offline" warning, and never blocks on connectivity. Details: [`docs/ARCHITECTURE_MOBILE.md`](docs/ARCHITECTURE_MOBILE.md).

## Project structure

```
lib/
├── main.dart                  # entry point
├── app/                       # composition: app widget, router, DI, locale
├── env/build_config.dart      # per-org --dart-define configuration
├── l10n/                      # app_en.arb, app_ha.arb (+ generated gen/)
├── core/
│   ├── constants/             # tool registry, submission state machine
│   ├── theme/                 # colors, spacing, theme (design tokens)
│   ├── widgets/               # design system (see docs/DESIGN_SYSTEM.md)
│   ├── db/                    # drift schema + SQLCipher open + key manager
│   ├── sync/                  # sync engine contract (impl in Phase 5)
│   └── services/              # scoring service contract (impl in Phase 7)
└── features/                  # one folder per feature
    ├── shell/  home/  capture/  communities/
    ├── my_work/  schedule/  settings/  auth/
    └── <feature>/{data,domain,presentation}/   # shape as features build out
docs/                          # design system, architecture, usage guides
tool/bootstrap.sh              # one-time project bootstrap
assets/seed/                   # option-list seed data
```

## Getting started

1. **Install Flutter** (stable ≥ 3.24) and Android tooling: <https://docs.flutter.dev/get-started/install>
2. **Bootstrap** (one time — generates the Android shell, pins minSdk 26, writes the manifest, fetches packages, runs codegen):
   ```bash
   bash tool/bootstrap.sh
   ```
3. **Verify and run**:
   ```bash
   flutter analyze
   flutter test
   flutter run
   ```

You should see the Capture grid with all 13 tool tiles, working tab navigation, and an instant English ⇄ Hausa switch in Settings. The published forms ship in the app bundle and are seeded on first launch, so a tool renders before it has ever synced. A tool that cannot render says which of the two reasons it is: one that is not built yet names its build phase (see [`BUILD_PLAN.md`](BUILD_PLAN.md)), and one whose document this device has not pulled says a sync will bring it.

### Pointing it at a local backend

Debug builds permit cleartext HTTP to **loopback only** — `127.0.0.1`, `localhost` and the emulator's
`10.0.2.2`. A LAN address is deliberately absent, and
`android/app/src/debug/res/xml/network_security_config.xml` explains why: a phone that trusts cleartext to an
arbitrary host on the network is one bad DNS answer away from handing over a bearer token. So the route to a
backend running on your machine is a tunnel, not a wider rule:

```bash
adb reverse tcp:8000 tcp:8000    # the API
adb reverse tcp:9000 tcp:9000    # MinIO, or photos and exports will not load
```

Then provision the handset at `http://127.0.0.1:8000` and run the platform's `make docker-dev` unchanged — its
default signs media URLs for `localhost:9000`, which is what the second tunnel makes correct. (The platform's
`make docker-lan` is for reaching the stack from a *browser* on another device; it signs media for the LAN
address, which loopback tunnelling does not want.)

After changing the drift schema or ARB files:

```bash
dart run build_runner build --delete-conflicting-outputs   # database code
flutter gen-l10n                                            # translations
```

## Deploying your own build (open source, self-hosted)

SMART CoMM-R is Apache-2.0 and single-tenant by instance: **each organization builds this app pointed at its own Platform instance.** No code edits are needed — everything is build configuration:

```bash
# Standard org build: preset server, users go straight to login
flutter build apk --release \
  --dart-define=INSTANCE_URL=https://commr.your-org.ng

# Locked-fleet build: users cannot change the server
flutter build apk --release \
  --dart-define=INSTANCE_URL=https://commr.your-org.ng \
  --dart-define=ALLOW_SERVER_OVERRIDE=false

# Generic build (no preset): first run asks for the server via QR or URL
flutter build apk --release
```

Fork identity (optional): set `ORG`/`APP_NAME` before running `tool/bootstrap.sh` to change the applicationId, and configure your own signing keystore in `android/key.properties` (never commit it — `.gitignore` already excludes it). Organization branding (name, logo) is **not** baked into the APK — it syncs from your instance's Organization Profile.

Dependency policy for redistribution: every package is Apache-2.0-compatible; **no analytics, telemetry, or tracking SDKs of any kind** (sovereignty constraint, M-NFR-006), no private dependencies.

## Languages

English and Hausa (`lib/l10n/app_en.arb`, `app_ha.arb`), switchable instantly in Settings and persisted per device. Option-list labels are bilingual via reference data with per-label fallback to English.

> ⚠️ The Hausa strings in this repository are engineering best-effort. **A native Hausa review is a release gate before any pilot** (tracked in Phase 12).

## The non-negotiables (checked every build phase)

1. **No capture flow contains a network call.** Only the sync engine networks.
2. **Every write lands in encrypted SQLite first.** Submit = state change, not a request.
3. **No "you are offline" interruptions.** Connectivity is sync-banner information only.
4. **Autosave on every field change.** Killing the app never loses an answer.
5. **Plain-language errors in the user's language.** Never codes, never stack traces.
6. **Status colours are law:** Pending amber · Synced teal · Needs-attention red · Approved green — with icon and label, never colour alone.
7. **Touch targets ≥ 48 dp** (56–64 dp for anything used while walking).

## Documentation

| File | Contents |
|---|---|
| [`BUILD_PLAN.md`](BUILD_PLAN.md) | Phased, multi-session execution plan with requirement traceability |
| [`docs/DESIGN_SYSTEM.md`](docs/DESIGN_SYSTEM.md) | Design principles, patterns, tokens, component usage |
| [`docs/ARCHITECTURE_MOBILE.md`](docs/ARCHITECTURE_MOBILE.md) | Layers, database schema, sync protocol, state machine |
| [`docs/USAGE_GUIDE_FIELD_WORKER.md`](docs/USAGE_GUIDE_FIELD_WORKER.md) | Plain-language guide for field workers |
| [`docs/USAGE_GUIDE_SUPERVISOR.md`](docs/USAGE_GUIDE_SUPERVISOR.md) | Guide for supervisors |

## License

Apache License 2.0 — see [`LICENSE`](LICENSE).
