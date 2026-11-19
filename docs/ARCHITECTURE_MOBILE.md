# Mobile Architecture

Implements the mobile portions of the SMART CoMM-R Holistic Software Architecture Document v1.0. This file is the working summary; the SAD is authoritative.

## Layering (SAD §6.3)

```
┌────────────────────────────────────────────────────────┐
│ PRESENTATION   Flutter widgets · one BLoC per workflow │
│                Hausa/English strings · pictograms      │
│                optimistic updates · queue status UI    │
├────────────────────────────────────────────────────────┤
│ DOMAIN         pure-Dart use cases                     │
│                ScoringService · quadrant derivation    │
├────────────────────────────────────────────────────────┤
│ DATA           repositories:                           │
│                reads local · writes local · ALWAYS     │
├────────────────────────────────────────────────────────┤
│ PERSISTENCE    SQLCipher SQLite (drift)                │
│                schema cache · submissions · outbox     │
│                media index · ref mirrors · cursors     │
├────────────────────────────────────────────────────────┤
│ SYNC ENGINE    background isolate (WorkManager)        │
│  (the ONLY     idempotent batch push · 3 delta pulls   │
│  network user) backoff+jitter · media upload (retried, │
│                not resumable — see D18)                │
└────────────────────────────────────────────────────────┘
```

**The rule that binds everything:** the UI never touches the network. Blocs depend on use cases; use cases on repositories; repositories answer reads locally and commit writes locally. The sync engine alone speaks HTTP, in the background, and its results surface as ordinary local-data changes.

## BLoC inventory (SRD-M §4.3)

`AuthBloc` · `ProjectContextBloc` · `SyncBloc` · `CommunityListBloc`/`CommunityCaptureBloc` (MOB-04) · `StakeholderBloc` (MOB-05) · `ResourceMappingBloc` (MOB-07) · `AssessmentBloc` (MOB-09) · `PrioritizationWizardBloc` (MOB-10) · `ProblemTreeBloc`/`ProblemAnalysisBloc` (MOB-11/12) · `ScreeningWizardBloc` (MOB-02) · `MyWorkBloc` · `ScheduleBloc` (MOB-13) — plus Monitoring/Reporting blocs as phases land.

## Local schema (`lib/core/db/tables.dart`, SRD-M §5.1)

| Table | Holds |
|---|---|
| `ref_states/lgas/wards/settlements` | geo hierarchy (server-authoritative; settlements allow flagged local additions) |
| `option_items` | bilingual option lists (seeded from asset, updated by reference stream) |
| `scoring_weights` | versioned weight-sets for MOB-09 on-device scoring |
| `form_schemas` | published schema versions; submissions bind to their capture version forever |
| `communities` | project communities mirror + own unsynced captures |
| `submissions` | every capture: client_uuid (UUIDv7), tool, version, payload JSON, state, seq, geo(+degraded flag), linked_to |
| `outbox_entries` | what still has to reach the server; batch bookkeeping |
| `media_index_entries` | sha256-addressed encrypted media files, upload state |
| `dip_days` | read-only approved DIP schedule for the team |
| `tracker_rows` | MON-01 living-tracker mirror + pending row deltas |
| `sync_cursors` | per-stream delta cursors |
| `kv_store` | device_id, seq counter, active project |

Encryption: SQLCipher AES-256; the key is generated on device and lives in the platform keystore (`db_key_manager.dart`). Remote wipe = destroy key + delete file.

## Submission state machine (FRD-M §6.1 — authoritative on device)

```
draft → queued → (push) → synced → under_review → approved
                                       ↘ rejected / redo_requested
                                            → (fix) → new linked draft → queued …
queued → needs_attention (ingest rejection) → (fix) → queued
```

Every state survives app kill and reboot (AC-M-SYS-020-A). Fix-and-resubmit always creates a **new linked version** — history is never overwritten.

## Sync protocol (SAD §7.1)

- **Identity:** `(device_id, client_uuid)` unique-indexed server-side; UUIDv7 minted at capture. Retried pushes are structurally incapable of duplicating (P-QA-2).
- **Push:** outbox drained in seq order, batches ≤ 200, `Idempotency-Key = device_id + batch_no`; server caches per-record responses 7 days and replays them byte-for-byte on retransmit.
- **Pull:** three cursored streams — `schemas`, `reference`, `inbox` (review outcomes, reassignments, wipe). Cursors advance atomically with applied data.
- **Time:** device clocks untrusted — `captured_at` is display-only; per-device `seq` orders; server stamps `received_at`.
- **Conflicts:** single-owner until approved (LWW is safe); tracker rows use row-version deltas with a human re-apply flow on staleness; reference data is server-authoritative.
- **Failure modes:** timeout → same batch, same key, backoff+jitter; unknown schema version → pull schemas then requeue; rejection → needs_attention with plain-language reason.

## Device data policy

Own data + assigned reference only · ≤ 500 MB including media backlog · confirmed-upload pruning · remote wipe on next contact · no PII in logs · no telemetry SDKs of any kind.

## Open-source distribution model

One codebase, per-organization builds pointed at each org's self-hosted instance via `--dart-define=INSTANCE_URL=…` (see `lib/env/build_config.dart` and README "Deploying your own build"). Branding syncs from the instance's Organization Profile; nothing org-specific is compiled in.
