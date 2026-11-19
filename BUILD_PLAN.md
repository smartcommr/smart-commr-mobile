# SMART CoMM-R Mobile — Build Execution Plan

This is the working plan for building the app **in phases across separate sessions**. Each phase is scoped to be completable in one or two focused sessions, ends in a shippable state, and traces to requirement IDs from SRD-M/FRD-M v1.1 and the Reporting Addendum.

## How to run a session

1. Open this file; find the first phase not marked done.
2. Load context: `README.md`, `docs/ARCHITECTURE_MOBILE.md`, plus the SRD/FRD sections cited by the phase.
3. Build to the phase's **Definition of Done**; keep `flutter analyze` clean and tests green throughout.
4. Before closing: run the **invariants checklist** (bottom of this file), tick the phase, note deviations inline.

A suggested opening prompt for each session:
> "Continue the SMART CoMM-R build at `~/Desktop/projects/xchangebox/smart_commr`. Read BUILD_PLAN.md and execute Phase N. Respect the invariants checklist and the design mantra."

---

## Phase 0 — Scaffold ✅ (this session)

Project skeleton, design system, navigation shell, i18n (en/ha), encrypted DB schema, docs, bootstrap tooling.

**DoD:** `bash tool/bootstrap.sh` → `flutter run` shows the Capture grid; tabs navigate; language switch works instantly; `flutter test` passes.

---

## Phase 1 — Foundation ✅

**Goal:** the boring load-bearing parts every later phase stands on.

> **Done 2026-07-24.** Deviations/notes: (a) seed asset replaced with the
> backend's canonical fixture — item codes now agree with the server by
> construction; loader upserts only. (b) `RefProjects` table added for the
> project context (schema still v1 — pre-release). (c) PIN-derived KEK
> already implemented in `PinService.deriveKek` for 2.3. (d) **Bug found in
> Phase 0 code during emulator DoD:** SQLCipher lib override ran in the UI
> isolate while drift opens the DB in a background isolate → crash on first
> open; fixed via `isolateSetup`. Verified on emulator: fresh install seeds
> and renders the grid, force-stop + relaunch clean, FLAG_SECURE blocks
> screencap. (e) Biometric enrollment is offered inline at PIN setup.

| # | Task | Traces to |
|---|---|---|
| 1.1 | Seed loader: parse `assets/seed/commr_option_lists_seed.json` → `option_items` on first launch (idempotent, versioned) | M-SYS-011 |
| 1.2 | `KvStore`-backed device identity: `device_id`, monotonic `seq` counter service | SAD §7.1 |
| 1.3 | `ProjectContextBloc`: active project in KV, context chip live on Home, project switch sheet | M-SYS-010, FR-M-003 |
| 1.4 | App lock: PIN create/verify screens (keystore-backed), biometric enrollment optional, **inactivity auto-lock** (5 min idle default + background threshold), Android `FLAG_SECURE` | M-SYS-002/004, AC-M-SYS-004-A |
| 1.5 | Form-field widget kit: `AppTextInput` (validators/formatters/affixes — payrep craft), numeric keypad input, date picker field, cascading geo picker (state→LGA→ward→settlement from ref tables) | M-SYS-041 |
| 1.6 | `Validation`/formatters utils: NG 11-digit phone, integers ≥ 0, RFC email | field contracts |
| 1.7 | Golden/widget tests for the field kit; unit tests for seq counter and seed loader | M-NFR-007 |

**DoD:** fresh install → seed loads; PIN lock arms and unlocks offline; pickers read seeded lists; tests green.

## Phase 2 — Auth & provisioning (first run, online-once) ✅

**Goal:** FR-M-001/002 end to end against the real backend.

> **Done 2026-07-25** (integration smoke against docker-dev pending — see
> below). Deviations/notes: (a) **QR server entry deferred to Phase 11**
> (camera lands there); manual entry with strict URL validation shipped.
> (b) No mock server was built — unit tests script the Dio transport
> directly; the thin **fault server** gets built in Phase 5 where
> failure-path integration tests start. (c) "Silent refresh at reconnect"
> is served by the on-demand 401→refresh interceptor; proactive
> reconnect-refresh joins the Phase 5 sync triggers. (d) Assigned projects
> aren't in the reference stream (contract v1) — pulled from
> `GET /projects/` at the sync gate; flagged as a v1.1 additive candidate.
> (e) Geo mirrors gained `name_ha` (backend serves bilingual names).
> (f) DoD AC-M-SYS-004-A is scripted at the logic layer
> (`test/core/ac_m_sys_004a_test.dart`). (g) **Live integration verified
> 2026-07-25** on the emulator against docker-dev: server setup → login +
> device binding → PIN → initial sync (schemas paged, 250 KB reference
> snapshot, 5 projects) → capture grid with project selected. Caught and
> fixed in the process: `ServerConfig.normalize` left a dangling `?` that
> swallowed request paths into the query string (regression-tested).

| # | Task | Traces to |
|---|---|---|
| 2.1 | Server setup screen: preset via `BuildConfig.instanceUrl`, else QR/manual entry (validated, stored) | M-SYS-001 |
| 2.2 | `core/network/`: single Dio + `AuthInterceptor` (bearer) + refresh-and-retry interceptor (401 → refresh, bounded attempts via `RequestOptions.extra`, session-expired hook) + `ErrorMapper` → `ApiException` with task-language messages | FRD §6.3 |
| 2.3 | Resilient token store: secure storage primary + encrypted file backup; DB-key manager gains the same backup. **Design decision:** the backup is wrapped by a **PIN-derived KEK** (Argon2id over the app-lock PIN) — a keystore-encrypted backup cannot survive keystore loss. Accepted trade-off: forgotten PIN *and* keystore loss = local data loss (server holds synced data) | M-SYS-001/006 |
| 2.4 | Login + device binding; `AuthBloc`; blocking first-run explainer when offline ("First sign-in needs internet — do this at your office") | FR-M-001 |
| 2.5 | Initial sync gate: reference + schema streams must complete once before Home unlocks; per-stream cursor resume on interruption | FR-M-001 alt flows |
| 2.6 | Daily unlock flow: PIN/biometric fully local; expired tokens never block; silent refresh at reconnect | M-SYS-002/004, FR-M-002 |
| 2.7 | **Develop against the real backend** (`~/Desktop/projects/personal/smart_comm-r`, docker-dev): its sync contract is frozen (`docs/sync-contract-v1.md` + `frontend/openapi.json`, backend phase 6 done) and `management/commands/fake_device.py` is the reference client. Build only a **thin fault-injection mock** (`tool/fault_server/`: timeouts, 500s, short-TTL tokens, unknown-schema, wipe instruction) for failure-path tests. Align `submission_state.dart` with contract §4 state vocabulary | contract v1 |

**DoD:** AC-M-SYS-004-A scripted as an integration test: airplane mode + expired token + correct PIN → Home with full capture capability.

## Phase 3A — Capture framework: schema, renderers, validation, drafts ✅

> **2026-07-25:** core engine built + unit/widget-tested (74 tests green):
> JSON-Schema parser (backend documents are BARE JSON Schema — no labels/
> sections/order; `x-ui` block flagged as backend v1.1 request; enum codes
> resolve bilingually via option_items), DraftRepository (autosave, exact
> kill-resume, submit→queued+seq+outbox, all tested), flat FormRenderer on
> the design-system kit, geo quartet folds into the cascading picker,
> /tool/:code routes schema-backed tools to the renderer.
> **Fixed 2026-07-25:** the "spinner" was GeoRepository missing from DI —
> the renderer's state constructor threw before first frame. Found in one
> attached `flutter run`; regression test now boots the REAL composition
> root and renders /tool/mob-02 (form + validation gate verified on-device
> against the live mob02 schema: 37-state picker, Send button).
> **Closed in 3B (2026-07-26):** BigSegmented now carries 2–3-option
> choices (segmented appearance, or any short list the document leaves
> unstyled), integer/decimal bounds validate against the schema's
> `minimum`/`maximum`, and capture-grid tiles carry a
> "Continue · n of m" line from the open draft's completed sections.

**Goal:** schema-driven rendering per the versioned rendering contract (SAD §7.2) — new tools become configuration, not code. *(Phase 3 is split 3A/3B: it is 2–4× the size of its siblings.)*

| # | Task | Traces to |
|---|---|---|
| 3.1 | Schema model: parse form-schema JSON (16 field types, bilingual labels, pictogram/voice-help refs, validation rules, skip logic) — shape per backend `form_schemas.document` (contract §3.1) | P-ADR-004 |
| 3.2 | Field renderer registry mapping field type → design-system widget (text, integer, date, enum→`BigSegmented`/`ChoiceTile`, multi-enum→tile list, reference→cascading picker, geo_point, repeatable-group→add-card, fixed-group). **photo / voice_note / signature render as disabled "available soon" placeholders** — their media plumbing is Phase 11; wiring real renderers there is a registry swap | M-UI-002/003/004 |
| 3.5 | Draft engine: autosave every field change to `submissions(state=draft)`; resume across restarts; "Continue (step 4 of 9)" affordance on tool tiles | M-SYS-021 |
| 3.6 | Validation engine mirroring server rules (required, ranges, enum-in-ref-cache, phone/email); required-field summary chips; Submit gates | M-MOB02-040 etc. |

**DoD (3A):** a flat fixture schema renders field-by-field; kill the app mid-entry → resume exactly; validation blocks and explains in the active language.

## Phase 3B — Capture framework: hub, wizard, repeatables, conformance ✅

> **Done 2026-07-26** (151 tests green; verified in an attached
> `flutter run` against the device's synced production documents).
> Deviations/notes:
>
> (a) **The whole of rendering contract v1 is now implemented**, not just
> the subset 3A rendered: every widget in `widget_matrix.json`, all
> appearances, `visible_when` skip logic, `constraints` merged with the
> JSON-Schema bounds the server enforces, `property`-bound groups (MOB-09's
> A–G over one `sections` object), repeatables with per-item required
> children, and `hidden`. Domain layer: `form_schema_doc.dart` (parser),
> `visible_when.dart` (evaluator), `form_validation.dart` (gates + pruning).
>
> (b) **BUILD_PLAN 3.3's "sections open as in-section wizards" is
> superseded** by contract §2, which the backend and the web preview both
> follow: `sectioned` sections open **full-screen**. Paging MOB-04's
> nine-short-field profile section one field at a time would have added
> eight taps to a coherent concern; repeatable groups already open screens
> of their own.
>
> (c) **A bare JSON Schema is now refused, not guessed.** 3A's fallback that
> derived a layout from types alone is gone — contract §2 says a renderer
> must refuse an unknown contract id, and mis-rendering production data is
> worse than an honest "this form needs a newer app" screen.
>
> (d) **Eleven published choice fields carry no schema `enum`** (MON-02's 13
> focus areas, MOB-09's sector lists): codes come from the bound
> `option_list` at render time. `OptionCatalog` resolves list → ordered
> items, intersected with the schema enum where the document pins one.
>
> (e) **Deferred-but-honest fields** (`FieldSpec.isAnswerable`): `geo_point`
> waits for 4.2, which owns the accuracy gate and degraded flag; media waits
> for P11; `computed` renders read-only until P7 scoring; `reference` over an
> unmirrored entity (stakeholder, organization, health_facility, submission)
> shows "available soon" rather than free text, since those payloads store
> ids. None of them block Submit — a dead-end form is worse than a partial
> one, and each is a registry swap later.
>
> (f) **Corpus vendored + drift-gated.** `test/golden/rendering/` is the
> backend's corpus verbatim (`tool/sync_rendering_corpus.sh`); the harness
> parses every published document, checks property coverage the way the
> backend's publish gate does, and fails when the widget/appearance/op
> vocabulary drifts. **It earned its keep the day it landed**: the re-sync
> brought REP-06/07 plus two additive appearances (`stepper`,
> `counter_sequence`) — `stepper` is now wired to `CounterStepper`, and
> `counter_sequence` degrades to a card list until P10.1.
>
> (g) `step_per_item` (MOB-10, P7) and `counter_sequence` (REP-07, P10)
> render as card lists — same payload, simpler flow, no crash.
>
> (h) Bug found in an attached run, invisible to widget tests: the new
> "Continue · n of m" tile line overflowed its tile by 5.8 px on the
> reference phone. Test font metrics differ from the device's, so the fix
> was structural (`Flexible` label) rather than a tuned aspect ratio.
>
> (i) Shared out of this phase: `PickerRow` + `SearchablePickerSheet`
> (`core/widgets/fields/picker_row.dart`) now back the geo cascade, every
> reference picker and `appearance: dropdown`; `AppTextInput.multiline`
> serves `longtext`.

| # | Task | Traces to |
|---|---|---|
| 3.3 | **Section Hub pattern**: section list with pictograms, completion ticks, "n missing" chips; sections open as in-section wizards (one concern per screen); save-on-back | M-UI-003 |
| 3.4 | **WizardShell integration**: schema-driven steps for wizard-class tools; review step with grouped summary + jump-edit | M-UI-002 |
| 3.7 | Add-card pattern for repeatable groups: card list, tap-to-edit, swipe-delete with confirm sheet, empty-state + add CTA | M-UI-004 |
| 3.8 | Rendering-contract conformance harness: golden-corpus fixtures shared with the web preview (CI) | P-ADR-004, SAD risks |

**DoD (3B):** a fixture schema renders as hub + wizard; conformance corpus green in CI.

## Phase 4 — First vertical slice: MOB-04 Community Mapping ✅

**Goal:** one tool, field-complete, proving the whole pipeline shape.

> **Done 2026-07-26** (171 tests green). The slice is driven end to end in
> `test/widgets/mob04_slice_test.dart` against the **production document from
> the golden corpus**, not a fixture. Deviations/notes:
>
> (a) **Found and fixed a silent data-loss path before building anything
> else.** Reference answers must carry the **server entity id** (contract §4:
> `reference` is "string (entity id)"; the server does
> `Community(state_id=payload["state"], …)`), but the geo mirrors were keyed by
> code only and the cascade wrote codes. The server would have accepted every
> submission — the JSON Schema only says "string" — and then failed to
> materialize the community, logging `IntegrityError` where nobody would look.
> Schema **v2** adds `id` to the four geo mirrors, and the payload carries it.
> A settlement added in the field has no server identity, so it travels by
> name with `settlement` unset rather than shipping a device-local id.
>
> (b) **Migration tooling is now in place** (the invariant that was waiting for
> the first post-Phase-1 schema change): snapshots in `drift_schemas/`,
> generated helpers in `test/generated_migrations/`, and `test/core/
> migration_test.dart` proving v1→v2 keeps an existing draft — the thing a
> worker cannot re-collect.
>
> (c) **4.7 (the community-picker gap) landed with this phase** rather than
> waiting: `pullCommunities()` fills the mirror from
> `GET /projects/{id}/communities`, so the seven tools that ask for a community
> have something to offer. A project whose fetch fails is skipped, never fatal
> — the sync gate must not strand a worker over reference data.
>
> (d) Submit grew two seams so tool-specific behaviour stays out of the
> renderer: `SubmissionMaterializer` runs **inside the submit transaction**
> (MOB-04's community promotion), and `PreSubmitCheck` runs before it (the
> duplicate guard). MOB-05's quadrant confirmation and REP-07's cross-checks
> plug into the same two.
>
> (e) The duplicate guard mirrors the server's `_duplicate_exists` (project +
> ward + case-insensitive settlement name) and **warns without blocking**: the
> flag rides on the row for the reviewer, exactly as the server's materializer
> does it.
>
> (f) `geo_point` is real now. Auto-fix on open, best-reading-wins accuracy
> readout, plain "Use this position" at or under the threshold, "Use anyway"
> below it with a `degraded` flag, and no fix never blocking. A position
> already captured is not silently replaced when the section reopens.
>
> (g) **4.6 is partly demonstrated.** The on-device half runs:
> `integration_test/durability_test.dart` queues a capture in the **real
> SQLCipher database** and finds it after a close-and-reopen. The full
> airplane→kill→reboot scenario is scripted in `tool/durability/run.sh` and its
> helpers are verified piecewise (install, launch, label→coordinate lookup,
> reboot wait, cold-start timing), but **it has not yet been run end to end**:
> `flutter test`/`flutter drive` uninstall the app when a run ends, which wiped
> the emulator's provisioning, and a full run needs a provisioned device
> against docker-dev. **Do this at Phase 5 entry**, where a provisioned device
> is needed anyway.
>
> (h) The communities list refreshes on tab return rather than watching a live
> query: the shell keeps tab branches alive, so a `watch()` subscription would
> live for the life of the app. The capture grid already works this way.

> **Entry note (found 2026-07-26, while checking 3B on device):** every
> `entity: community` picker — MOB-05/07/09/11/12, MON-02/04 — renders empty,
> because **nothing writes the local `communities` mirror yet**. Communities
> are project-scoped captured data, so the frozen `/sync/reference` stream
> does not carry them (its kinds are state, lga, ward, settlement,
> regulatory-authority, organization, health-facility, option_list) and
> `initial_sync_service.dart` has nothing to apply. Two writers are needed,
> both in this phase: 4.4 for the device's own captures, and **4.7 for
> communities other workers already mapped**.
>
> **Contract inconsistency to raise with the backend:** the rendering
> contract's `widget_matrix.json` lists `community`, `stakeholder` and
> `submission` as reference entities resolved "over the reference stream"
> (§5), but the sync contract's reference stream carries none of the three.
> The real channels are `GET /api/v1/projects/{project_id}/communities` for
> communities and local captures for stakeholder/submission — either the
> rendering doc's §5 wording needs correcting or communities join the
> reference stream in v1.1. Until it is settled, the client special-case
> below mirrors the one Phase 2 already makes for assigned projects.

| # | Task | Traces to |
|---|---|---|
| 4.1 | MOB-04 form (7 sections) on the Phase 3 framework; repeatable structures/influencers/organizations | M-MOB04-010, FR-M-010 |
| 4.2 | GeoPoint capture: auto-fix on section open, live accuracy readout, Accept at ≤ 50 m, "Use anyway" below threshold with degraded flag; "No fix" never blocks | M-SYS-030, SAD §9.5 |
| 4.3 | Duplicate guard: settlement+ward match → warning sheet with existing record summary; Continue-flagged or Open-existing | M-MOB04-030 |
| 4.4 | Submit → outbox with client_uuid (UUIDv7), seq, captured_at, geo; confirmation with sync chip | M-SYS-020 |
| 4.5 | Communities list + detail (offline, per-project): cards with settlement, ward, population, accessibility badge, sync status; tool shortcuts on detail | M-MOB04-020 |
| 4.7 ✅ | **Project communities pull** (`pullCommunities()` beside `pullProjects()`): `GET /api/v1/projects/{project_id}/communities` → `communities` rows with `serverId` set, at the sync gate and on project switch. Without it a worker joining an already-mapped project sees empty community pickers in seven tools; `ReferenceRepository.optionsFor('community')` is already project-scoped and waiting for rows | M-SYS-010, FR-M-012 |
| 4.6 | **AC-M-SYS-020-A durability test**: airplane mode → complete form → force-kill + reboot (emulator scripted) → submission `queued` on relaunch. **This task builds the scripted-emulator integration harness** (adb airplane/kill/reboot wrappers) all later phases reuse; start tracking cold-start time on the low-RAM AVD from here | AC-M-SYS-020-A |

**DoD:** a field worker persona can map a community end-to-end offline; durability test in CI.

## Phase 5 — Sync engine (the heart) ✅

**Goal:** FR-M-020 complete; the app earns "exactly once".

> **Done 2026-07-28** (274 tests green, analyzer clean; DoD green on the API-35
> AVD against docker-dev — see (q)). All of 5.1–5.9 built. Deviations, findings,
> and the two hardware observations shipped open:
>
> (a) **The four foreground triggers are the whole correctness story**, as the
> strategy note intended: app foreground (`app_lock_gate.dart`), capture submit
> (`form_renderer_screen.dart`), pull-to-sync (Home and My Work), and reconnect
> (armed by `onAppForegrounded`, fired by `NetworkService.reconnects`). Runs
> **coalesce** rather than queue — with four triggers plus a background task,
> concurrent `syncNow()` is routine, and two drains racing over one outbox is
> precisely how a batch number gets reused.
>
> (b) **Push before pull, always.** If a flaky connection affords one round
> trip it should carry the worker's captures out, not somebody's option-list
> edit in. And a push that stopped because the network went away or the session
> is unusable **skips the pull entirely** — it has already answered the question
> the pull would ask, and three more doomed round trips would bury the real
> reason under a transport error.
>
> (c) **`tool/fault_server/` is built** (deferred here from 2.7). A real
> instance will not expire a token mid-push, hang a socket, or order a handset
> wiped because a test asked, so those paths had no end-to-end coverage.
> `test/core/fault_paths_test.dart` drives the real services over a real socket
> against it — hung socket, 500-then-retry, token expiry mid-push, refresh
> failure, unpublished tool, byte-identical replay, and the full wipe. It runs
> **in CI**, unlike `test/live/`. The mock is deliberately thin and says so in
> its README: one detailed enough to be believed is one that drifts.
>
> (d) **P-QA-2's "byte-for-byte" is stronger than the server can deliver.** The
> replay cache is a `jsonb` column and Postgres does not preserve key order
> through it — verified against docker-dev 2026-07-26, where the first response
> came back ordered `batch_no, received_at, results, id_map, clock_skew_seconds`
> and the replay `id_map, results, batch_no, received_at, clock_skew_seconds`.
> Every **value** is the original, including each `server_id` and `received_at`,
> so the guarantee that matters is untouched and a client parses JSON anyway.
> The live test asserts value-identical and explains why; the fault server can
> hold the literal wording, so one test does. **Raised with the backend as a
> wording fix, not a bug.**
>
> (e) **The rejection path splits on `errors[]`, not on the status.** A
> `rejected` verdict with field-level errors is the worker's to fix and becomes
> needs-attention. A `rejected` verdict with an **empty** `errors[]` means
> nothing is wrong with the payload — this instance has no published schema for
> the tool — and no edit can fix that, so the record is requeued behind a
> backoff instead of landing in someone's queue as their problem. After
> `maxServerRejectRetries` it is surfaced rather than looped on forever.
>
> (f) **Diagnostics posts to an endpoint contract v1 does not have.** There is
> no `/sync/diagnostics`, and nothing else in the contract can carry a bundle
> without polluting a review queue (a `tool_code` would land it in a
> supervisor's approval list). So `DiagnosticsService` posts to the route mobile
> needs and, on 404, tells the worker plainly instead of pretending — the log
> stays on the phone and the copy button hands it over another way. **The one
> additive route v1.1 needs to close M-NFR-005.**
>
> (g) **Wipe needs no ack, and finishes at boot.** `device_id` lives in the
> database being destroyed, so the device re-mints one at next login and the
> server's flag on the old device row can never reach it again. The destructive
> half (destroy key, then delete ciphertext + WAL + SHM) runs **before the
> database is opened** at boot: doing it in-process either bricks the app on a
> kill between the two steps, or leaves captures readable. Every interruption
> point lands somewhere safe and the operation is idempotent.
>
> (h) **4.6's blocker is cleared.** `tool/durability/provision.sh` takes a bare
> handset to signed-in-and-synced repeatably, which is what `flutter test` /
> `flutter drive` uninstalling the app kept undoing. `run.sh` and `adb_lib.sh`
> were hardened against things only real runs surface: `/auth/token` throttling
> (a 429 is waited out and named, not reported as a broken backend), the
> duplicate-warning branch on a re-run, and a geo chain **discovered from the
> instance** rather than hardcoded — "Kano → Rano" passed on one dataset and
> failed confusingly on every other.
>
> (i) **Still owed, needing hardware rather than code:** the WorkManager task
> (5.4) is written to the isolate rules — own drift connection, own keystore
> read, `DartPluginRegistrant.ensureInitialized()`, always reports success so
> the OS never schedules a retry that duplicates the outbox's own backoff — but
> has **not been observed firing on a real Tecno/Infinix**, which is the only
> place that claim can be made. Nothing depends on it by design.
>
> (j) **On-device run, 2026-07-27 — one bug fixed, one still open. The phase
> is not closed.**
>
> *Fixed:* **the foreground triggers were never armed on a cold start.**
> `AppLockGate` armed them from `didChangeAppLifecycleState`, and Flutter
> delivers no `resumed` event for a launch — the app is already resumed when the
> first frame builds. So a freshly launched app had no connectivity
> subscription, no reconnect listener and no app-open sync at all. Shown from
> outside the code: two captures queued, network up, badge stuck on "2 waiting
> to send" indefinitely; a single background/foreground flipped it at once. This
> is the worst-shaped failure the field could have — open the app with no signal
> (the normal case), capture all day, walk into coverage, and nothing leaves the
> phone. Fixed with a post-frame `onAppForegrounded()`; pinned by
> `sync_banner_test.dart` "launching the app arms the foreground triggers".
>
> *The symptom:* after reconnect the app reached a state it must never be in —
> banner "All data sent" (which counts **outbox rows**), My Work "Waiting 2"
> (which counts **submissions in `queued`**, stable across a tab round-trip so
> not a stale view), and nothing new on the server. The device's own diagnostics
> carried **no `push_batch_sent` at all**, and `sync_run_started` entries with
> **no completion event** after them — no `sync_run_finished`, no
> `sync_skipped_offline`, no `sync_run_failed`.
>
> *A real robustness bug found from that signature — but **not** the cause of
> this symptom (re-tested on device 2026-07-27, the scenario failed
> identically):* `NetworkService.isReachable` awaited `connectivity_plus` —
> **a platform channel, with no timeout**.
> `ApiClient.probe` was bounded; this was not. `_run()` asks this question
> before anything else, so a binder that never replies leaves the run
> permanently outstanding; runs coalesce on `_inFlight`, which is cleared in
> `whenComplete`; so **one hung question disables sync for the rest of the
> process** while every later trigger silently joins the dead run. The engine
> already treated a connectivity plugin that *throws* as "offline" — one that
> never answers now reads the same way (`interfaceTimeout`, default 5 s).
> Regression test: `sync_plumbing_test.dart` "a connectivity channel that never
> answers reads as offline, and does not wedge the engine forever".
>
> *(Superseded by (o): the "engine deciding offline against a working network"
> below was read off a screen that had stopped refreshing. Kept for the trail.)*
>
> *Where it stood at the time:* the
> scenario fails at exactly the same point. The diagnostics still show
> `sync_skipped_offline` **after** the radio came back, while Android reports
> the default network `WIFI CONNECTED … VALIDATED` and the emulator reaches the
> instance over HTTP (200). So the engine is deciding "offline" against a
> working network, for a reason not yet identified. Ruled out: a stale LAN
> address (the scripts now discover it), the emulator's route to the host, and
> a hung connectivity channel (now bounded, and it changed nothing).
>
> *And a caution on the cold-start fix above:* it is proven by widget test, but
> **not yet observed working on the device**. In the last check the app was
> reinstalled (data kept), launched and driven for several minutes, and the
> diagnostics recorded **no run at all** — the newest entry stayed an hour old.
> Either the launch trigger still is not firing in the real composition root
> (where `AppLockGate` sits in `MaterialApp.builder`, not in a test harness's
> `home:`), or the run is failing before its first log line. A green test and a
> working app are different claims here, and only the second one matters.
>
> *(l) The instrumentation was added — and reading it uncovered why none of the
> above could be diagnosed: **on device, every diagnostics entry that carries a
> detail map is silently dropped.***
>
> `queue_depth` was added to `sync_run_started` and `queue_remaining` to
> `sync_run_finished`. A clean provision + scenario run then produced a log
> containing **only `sync_skipped_offline`** — four of them across 15:47–15:53,
> confirmed by scrolling — and **zero `sync_run_started`**, even though
> `_run()` writes that line immediately *before* the skip, every time. The one
> difference between the two writes is the detail map. In the previous build
> `sync_run_started` carried no detail and appeared reliably; it disappeared the
> moment `queue_depth` was attached to it.
>
> **This retracts an earlier conclusion in this note.** "No `push_batch_sent` in
> the log, therefore no push was ever attempted" was unsound: `push_batch_sent`,
> `push_batch_applied` and `sync_run_finished` *all* carry detail, so the log
> could never have recorded them on this device whether they happened or not.
> Corroborating that they did happen: the two captures left stranded by an
> earlier run were found `Sent 2 / Waiting 0` after a later launch.
>
> What has been checked, so the next person does not repeat it:
>
> * The device **is** running the new code — `kernel_blob.bin` in the installed
>   APK contains `queue_depth` (4 occurrences).
> * `sync_skipped_offline` is reachable **only after** the `sync_run_started`
>   write, in the same `try`, with nothing between them but `pendingCount()` and
>   `isReachable()`. Seeing the skip proves the earlier write was attempted.
> * It does **not** reproduce off-device. `diag_persistence_test.dart` exercises
>   the same round trip over a real **file-backed** database and over
>   `NativeDatabase.createInBackground` — the executor shape the app actually
>   uses — and both pass. So neither the file nor the isolate boundary is the
>   cause; **SQLCipher is the remaining suspect**, and a VM test cannot reach it.
>
> It failed invisibly because `DiagLog._write` swallows everything
> (`on Object { return; }`). That swallow is deliberate and right in principle —
> diagnostics must never be the reason a sync run fails — so it stays, but it is
> now **reported**: `droppedWrites` / `lastDropError` counters, a
> `FlutterError.reportError` in debug (so it reaches console, `flutter run`,
> logcat and any `onError` hook), and a debug-only banner on the Sync log screen
> so it is visible **on a device with no debugger attached** — the case that
> actually cost the day.
>
> *(m) Deploying that reporting did not confirm the detail-map theory — and
> caught a hazard the instrumentation itself had introduced.*
>
> With reporting live: `droppedWrites` stayed **0** and no banner appeared, so
> nothing was being swallowed in that process. What the run *did* show is that
> after launch and a manual pull-to-sync, **no log entry was written at all** —
> the newest entry stayed an hour old. So the problem is upstream of the log:
> runs are not reaching it. (Caveat: the counters are per-process and cannot
> report drops from an earlier launch, so the detail-map theory is unconfirmed
> rather than disproven.)
>
> The hazard, found by reading the change back: the first cut awaited
> `_push.pendingCount()` **before** writing `sync_run_started`, which made a
> run's first log line depend on a database query completing. A stalled query
> there yields a run with no log, no completion, and — because runs coalesce on
> `_inFlight` — no further syncing at all for the life of the process. That is
> the very failure under investigation, so the measurement could have caused or
> deepened it. Now routed through `_queueDepth()`: bounded at 2 s, never throws,
> `-1` meaning "could not be measured", applied at all three call sites. **A
> measurement that can break the thing it measures is worse than none.**
>
> Until this is fixed the on-device log cannot be used as evidence for anything,
> which is the single biggest reason this phase stayed open: **M-NFR-005's whole
> promise is that a handset can say why it stopped syncing, and right now it
> drops exactly the entries that carry the measurements.**
> Everything above is stuck on one unobservable — whether the outbox holds the
> two captures or is empty. `DiagnosticsService.buildBundle` already computes
> `queue_depth`; emitting it with `sync_run_started` would separate the two
> hypotheses in a single run: *outbox full but never drained* (a trigger or
> reachability fault) versus *outbox empty while submissions sit in `queued`*
> (an enqueue fault at submit, i.e. Phase 4.4, and silent stranding of a
> worker's captures). Guessing between them from the outside has already cost
> more than the instrumentation would.
>
> *Independent of all that:* **"All data sent" is not evidence of delivery** —
> it only means the outbox is empty, which is how this survived a whole
> scripted run unnoticed. The banner counts outbox rows while My Work counts
> submission states, so the two can and did disagree on screen. Worth
> reconciling so a worker can never see "All data sent" and "Waiting 2" on the
> same device, whichever way the bug above resolves.
>
> (n) **`flutter run` attached, 2026-07-27 — the app ANRs, and a hash loop was
> running on the isolate that draws.**
>
> One minute with a debugger attached showed what a day of black-box probing
> could not: Android's **"SMART CoMM-R isn't responding"** dialog, and in
> logcat `ANR in africa.ehealth.smart_commr … Input dispatching timed out …
> Waited 5011ms`. The main thread was **executing Dart** at the time
> (`[anon:dart-code]`, `state=R`) — CPU-bound on the UI isolate, not blocked on
> I/O.
>
> That is a strong candidate for the whole day's confusion: a frozen app does
> not sync, does not log, and its `uiautomator` dumps go stale or empty, which
> is exactly the pattern that kept being read as a sync defect. **It is not
> proven to be the cause** — an earlier ANR file timestamped 12:08, mid-run,
> turned out to belong to a different process, so the only confirmed app ANR is
> the one under `flutter run` in debug.
>
> *Fixed on its own merits:* `PinService._pbkdf2` ran 30 000 rounds of
> HMAC-SHA256 in a tight synchronous loop **on the UI isolate**, on every
> unlock — the most frequent interaction the app has (M-SYS-002/004), on the
> slowest hardware in the fleet. ~90 ms on a development Mac; Tecno/Infinix are
> an order of magnitude slower and a debug build slower again. Now derived off
> the calling isolate above `isolateThresholdRounds`.
>
> The threshold is load-bearing, not tuning: sending *every* derivation to an
> isolate hung the whole suite (10 s → 600 s+), because awaiting a real isolate
> inside `testWidgets` deadlocks against its fake clock. Cheap test rounds stay
> inline; production work goes off-thread, with one test exercising the isolate
> path since every other PIN test uses too few rounds to reach it.
>
> **Method note worth keeping:** the harness avoids `flutter run` because it
> uninstalls the app on exit, which is fatal to a *durability* scenario. That is
> true and irrelevant to a *diagnosis* session, and conflating the two is what
> made this day expensive. Reproduce with the debugger attached first; script it
> afterwards.
>
> (o) **The defect, found and fixed: My Work never refreshed. The sync engine
> was correct the whole time.**
>
> ⚠️ *An earlier revision of this item claimed the opposite — "captures stranded
> with no outbox row … data loss". That was wrong, and it is left recorded here
> because the reasoning error is the instructive part: the conclusion came from
> reading two on-screen numbers and assuming both were live.*
>
> Instrumenting `PushService` settled it in one run:
>
> ```
> [P5DEL] drain start, outbox=1
> [P5DEL] markSynced id=019fa580-… submissionsUpdated=1
> [P5DEL] markSynced id=019fa580-… communitiesUpdated=1
> [P5DEL] accepted/duplicate status=accepted rowKnown=true
> ```
>
> The push succeeded, the server accepted the record, the submission was marked
> `synced` and the outbox emptied — all correct, all in one transaction. Then a
> **fresh app start showed `Sent 1` and an empty Waiting tab**, on the same
> device, with no other change. Nothing was ever stranded.
>
> What was actually broken: `MyWorkScreen` read its counts in `initState` and on
> tab return, and **never listened to `SyncEngine.runs`**. A worker who walks
> into signal with that tab open watches a capture sit in "Waiting" for as long
> as they look at it, while it has already reached the server. Only a restart
> corrects the display — which nobody would think to do, and which is why the
> stale tab was mistaken all day for proof that sync was broken.
>
> Fixed by subscribing to the engine's run stream and re-reading when a run
> finishes, the way `SyncCubit` already did — that asymmetry is exactly why the
> banner and the tab disagreed. `DiagnosticsScreen` had the identical defect
> (which is why `sync_run_started` never appeared in the on-device log despite
> writing successfully) and is fixed the same way. Regression test:
> `my_work_triage_test.dart` "a sync finishing while the screen is open updates
> it" — verified to fail with the listener removed.
>
> *Also ruled out along the way, each with evidence:* the engine hanging, an ANR
> (zero during a failing run), diagnostics dropping detail-bearing entries (the
> write succeeds), and an unreachable instance (real, and fixed — see (p)).
>
> **The lesson, and it is the phase's most expensive one:** a screen that does
> not refresh is indistinguishable from a system that does not work. Three
> separate wrong diagnoses came from trusting a stale readout. Instrument the
> code; do not interrogate the UI.
>
> (p) **Two harness faults that made the above almost impossible to see.**
> `default_lan_ip()` picked en0 and assumed it routed; the address moved twice
> in one session and at one point stopped answering while docker-dev was up on
> localhost throughout. Worse, `provision.sh` verified the URL **from the Mac**,
> so it baked a URL into the APK the handset could not open — and the engine
> then correctly reported "offline" for an hour, which was read as a Phase 5
> defect. Now `resolve_instance_url` tries `10.0.2.2` first (the emulator's host
> alias, immune to Wi-Fi changes), falls back to the LAN address for physical
> handsets, and **verifies from the device**. It also resolves a separate
> `HOST_INSTANCE_URL` for this Mac's own curls, because `10.0.2.2` means nothing
> here — conflating the two broke provisioning the moment the first fix landed.
>
> **Method note:** the trace that cracked this was six `print` statements in
> `_run()` read back through `adb logcat`. Every earlier theory came from
> inferring across a blind channel. Instrument the code, do not interrogate the
> UI.
>
> (q) **The DoD passes on hardware — 2026-07-28. Signed off.**
>
> ```
> 2 captures queued, 2 process deaths — still no signal
> the banner says: All data sent (after 25s)
> saw: Sent 2 · saw: Nothing is waiting to send
> server holds 'P5-232505-1' exactly once (state: synced)
> server holds 'P5-232505-2' exactly once (state: synced)
> PASS — reconnect drained the queue unattended, and the server stored each
>        record exactly once
> ```
>
> Nothing was tapped after the radio came back: the reconnect trigger fired on
> its own, which is the whole claim of the phase.
>
> The last thing standing was the scenario, not the app. `sync.sh` closed by
> counting settlement names in `/projects/{id}/communities`, which lists only
> **materialized** community rows — and those appear on supervisor approval, not
> on ingest — so a capture that synced perfectly read as missing. It now counts
> ingested rows in the instance database, which sees the record the moment the
> server commits it, independent of review state. That is a `docker exec`
> dependency on local docker-dev, which is what this scenario targets anyway
> (overridable via `DB_CONTAINER`/`DB_USER`/`DB_NAME`).
>
> The re-push/`duplicate` probe is deliberately *not* used here: it needs the
> `device_id` and `client_uuid`s, which live in the handset's SQLCipher store
> and cannot be read from a shell. It stays in `test/live/`, where the ids are
> known by construction, and that test still covers the channel a real device
> has.
>
> **Shipped open, neither blocking:** the WorkManager task has still never been
> observed firing on a real Tecno/Infinix (see (i) — nothing depends on it by
> design), and `run.sh`'s full airplane→kill→**reboot** leg still wants one
> clean logged pass. Both need hardware time rather than code.
>
> (r) **The long-running "sync defect" is CLOSED — 2026-07-30. It was a
> head-of-line block, and every earlier theory was wrong.** Found in twenty
> minutes by doing what the phase's own notes prescribe and had not been done:
> putting tagged `debugPrint`s through `syncNow`/`_run`/`_nextBatch`/
> `_applyFailure`, attaching `flutter run`, and reading the trace. It said:
>
> ```
> [COMMR-SYNC] run start; queue_depth=3        <- the run DOES happen
> [COMMR-SYNC] reachable=true                  <- the network IS up
> [COMMR-SYNC] diag wrote "push_batch_replayed"
> [COMMR-SYNC] diag wrote "push_batch_sent"    <- detail-bearing entries DO persist
> [COMMR-SYNC] batch 1 FAILED kind=server status=500 attempts=13 records=1
> [COMMR-SYNC] drain done; sent=0 stopped=PushStop.serverError
> ```
>
> **One record, batch 1, thirteen attempts, HTTP 500 every time.** The batch
> keeps its number so the retry is a replay, and `_nextBatch` gives an in-flight
> batch **absolute queue priority** — so that single record blocked the two
> behind it indefinitely, with backoff pinned at the 30-minute ceiling. The
> `validation` path had already reasoned about exactly this ("must not become an
> infinite loop over the head of the queue — that would silently stop every
> later capture from ever syncing"); the reasoning was never carried across to
> 500s, where the same thing happens more slowly and so looks like a different
> bug. Fixed by applying the ceiling `maxServerRejectRetries` already defines:
> below it keep replaying, at it surface those records as needs-attention and
> **let the queue move**. One bad record must cost its own delivery, never
> everyone else's.
>
> **Three earlier conclusions this disproves, all of them recorded as suspicions
> in this very section:** the diagnostics log does *not* drop detail-bearing
> entries (`push_batch_sent` and `sync_run_finished` both persisted); SQLCipher
> was never implicated; and `_inFlight` was not wedged — it cleared on every run.
> The log had looked empty because nothing was *succeeding*, not because writes
> were failing.
>
> (s) **A second, quieter defect fixed with it: "All data sent" was a lie.**
> `PushStop.nothingEligible` means nothing was eligible *this second* — a row
> inside its backoff window is still waiting — and the engine mapped that to
> `SyncOutcome.upToDate`. That is precisely the banner-says-sent /
> My-Work-says-Waiting-n contradiction this section describes, and it was a
> one-line mislabel rather than the data loss it was read as at the time. The
> outcome now reads the queue depth it already measures.
>
> (u) **What the 500 actually was, once the port fight was cleared: an
> unresolvable `project` reference (D5).** With docker finally the only listener,
> the traceback was one query away — `ForeignKeyViolation … Key
> (project_id)=(019fb036-…) is not present in table "projects_project"`. The
> project had been **recreated server-side with a new id**, so the device's
> mirrored id was dangling. The server does not check the reference; it inserts
> and lets Postgres object, which surfaces as a **500** — a transport failure by
> contract, so the device is *designed* to retry it forever. And `push_batch`
> wraps the whole batch in one transaction, so one such record can take up to 200
> good captures down with it. Written up as D5 in
> `docs/BACKEND_SCORING_FIXES.md` and now first in the fix order.
>
> **That same recreation explains the other loose end from Phase 7**: a project
> re-created under a new id makes every device's stored choice dangle, so
> `activeProject()` stopped resolving and the chip read "No project selected" for
> a worker who had selected one — which is how captures came to be stamped with
> no project at all (Phase 7 (n)). The two unexplained things were one cause.
> Mobile now clears the dangling entry and logs `active_project_vanished`, so the
> next occurrence is visible rather than mysterious; it cannot recover the id, and
> should not pretend to.
>
> (t) **And an environment fault that made the whole thing far harder to see:
> two servers were fighting over port 8000.** docker-dev binds `*:8000` while a
> host `manage.py runserver 8000` binds `127.0.0.1:8000`, and the loopback bind
> wins — so the emulator's `10.0.2.2:8000` reached the **host** process, whose
> console nobody was watching, while every `docker compose exec` query inspected
> the other one. They share the Postgres, so records written by one were visible
> in the other, which is exactly the kind of half-consistency that makes a
> reading untrustworthy. `docs/TESTING_GUIDE.md` already warned about this port
> fight; the warning needs to be a *check*, not a note. Verified after the fix:
> the two stranded captures reached the server and the poison record surfaced as
> "This could not be sent · Malformed response" with a Fix-and-send-again action.
>
> (k) **The harness cost more than the engine did.** Six blockers, each hiding
> the next, all fixed in `tool/durability/`: the location permission dialog
> (granted up front — a clean install clears it and 4.2 asks on section open);
> `ui_reveal` only scrolling down; `unlock` racing the first frame; "Waiting to
> send" asserted on the capture grid, which never shows it; and two that
> corrupt silently — **a swipe across the soft keyboard is glide typing** (it
> appended `to to to to…` to the field just filled) and **taps land on the IME**,
> because uiautomator reports the widgets behind it at their normal coordinates.
> Provisioning also never selected a project, so captures travelled with
> `project: null` and were invisible in every project-scoped view.

> **Strategy note:** foreground triggers (app open, capture submit, pull-to-sync, reconnect while foregrounded) are the **primary** sync path. WorkManager background sync is opportunistic bonus — Tecno/Infinix/Itel OEMs aggressively kill background work, and those are the actual field devices. The background isolate needs its **own drift connection** and keystore read from background context (the UI isolate's connection cannot be shared); `workmanager` platform quirks apply. Never let correctness depend on background execution.

| # | Task | Traces to |
|---|---|---|
| 5.1 | `NetworkService`: connectivity_plus + real reachability probe, background-aware (payrep pattern) | — |
| 5.2 | Push: outbox drain, batches ≤ 200 by seq, `Idempotency-Key = device_id+batch_no`, per-record result application (server_id mapping, state transitions), exponential backoff + jitter | M-DATA-001, P-QA-2 |
| 5.3 | Pull: schemas / reference / inbox streams with per-stream cursors advancing atomically with applied data; inbox applies review outcomes, reassignments, wipe instructions | M-DATA-002, FR-M-020 |
| 5.4 | WorkManager background task (connectivity + charge aware; ≤ 2%/day battery budget) + foreground triggers + manual pull-to-sync | M-SYS-022, M-NFR-004 |
| 5.5 | Sync banner: per-stream freshness, counts pushed/pulled; `SyncBloc` | M-UI-006 |
| 5.6 | Rejection path: state → needs_attention with plain-language reason; **My Work triage** tabs (Drafts · Pending · Needs attention · Synced + review chips); fix-and-resubmit creating linked versions | FR-M-021, M-SYS-020 |
| 5.7 | Remote wipe honoured on inbox instruction: ack → destroy key + delete DB → first-run state | M-SYS-003 |
| 5.8 | Integration test: full sync round-trip against the **real backend (docker-dev)** — double-push idempotency (verify byte-identical replay end-to-end), schema-unknown requeue via the fault server | M-NFR-007, P-QA-2 |
| 5.9 | **Field diagnostics** (telemetry SDKs are banned, so): local PII-free ring-buffer log + user-triggered "Send diagnostics" through the sync channel; surfaced in Settings | M-NFR-005 |

**DoD:** 3-day-offline simulation (compressed): capture n records, two process kills, reconnect → server has exactly n, device states converge. — *Scripted against the real backend as the last test in `test/live/sync_roundtrip_live_test.dart`: n = 7 queued with no route to the server, three offline drains, then six relaunch-shaped drains (a fresh `PushService` per iteration, so only committed state carries over) → outbox empty, every row `synced`, seven distinct server ids, and the server itself answering `duplicate` for all seven when asked again under a fresh batch number.*

## Phase 6 — MOB-05 Stakeholders + MOB-07 Resources ✅

> **Done 2026-07-28** (308 tests green; `analyze --fatal-infos` clean, ARB
> parity 242 keys, release APKs 21.5 / 25.2 / 27.1 MB per ABI — see (j), which
> is also where the size budget itself changed). Both tools already
> *rendered* on the Phase 3 framework, so the phase was about the four things
> a published document cannot say. Deviations and findings:
>
> (a) **A third seam, and the last one.** `CaptureAugmentation` joins
> `SubmissionMaterializer` (inside the submit transaction) and
> `PreSubmitCheck` (just before it), and runs at *render* time: `adapt` returns
> a modified `FieldSpec` (MOB-05's reason prompt), `below` hangs a read-only
> widget off a field (the quadrant card), `prefill` fills a blank answer
> (MOB-07's completed-by). Returning a whole `FieldSpec` rather than a label
> override is what keeps it to one hook — the adapted spec is simply the one
> the field renders from, so the change reaches the control, the heading and
> the error line without being threaded through each.
>
> (b) **The quadrant is never in the payload.** MOB-05's document is
> `additionalProperties: false` and declares no `quadrant`, so a device that
> added one would have every capture rejected by the server's schema
> validation at ingest. It is derived for the screen and for the local mirror
> only, by a copy of `QuadrantService.derive` pinned to the backend's own
> truth table in `test/core/quadrant_test.dart` (6.5). `derive` is total and
> matches the server's Monitor fallback; `maybeDerive` returns null until both
> levels are answered, because an empty form must not tell a worker the person
> they have not classified is one to monitor.
>
> (c) **"Others, specify" had nowhere contract-legal to go, so the text rides
> the choice it qualifies** (`others` → `others:Radio jingles`). Eleven option
> lists carry `allows_other_text` and the SRD asks for a companion on each, but
> the rendering contract has no companion widget and no companion property.
> One entry per chosen strategy, no invented key, the server stores the list
> verbatim. **Raise with the backend:** v1.1 should give these lists a real
> companion property, at which point `domain/other_text.dart` becomes a
> two-line migration. Implemented generically over refdata, not per tool, so
> MOB-02/09/10 inherit it.
>
> (d) **"Edit own until approved" ships narrower than the SRD asks, on
> purpose.** The push record (sync-contract §2) carries **no `supersedes`
> key**, and the server materializes one `Stakeholder` per submission — so a
> correction sent after the record reached the server arrives as a second,
> unrelated stakeholder in the supervisor's matrix, not a replacement. What is
> offered instead is a real window: a record still in the outbox is *withdrawn*
> (back to `draft`, out of the outbox, off the list, same `client_uuid`) and
> re-submitted corrected. The withdrawal re-reads the outbox row inside its own
> transaction and refuses once a `batchNo` is stamped — past that point a
> retransmit replays the server's original response for seven days, so an edit
> would either vanish or land depending on whether the first attempt arrived.
> The sheet says which case a record is in. **Raise with the backend:**
> `supersedes` on the push record, or a stakeholder-update channel.
>
> (e) **No `syncState` column on the stakeholder mirror.** `Communities` has
> one and *nothing ever calls `setSyncState`*, so a community captured on this
> device reads "Waiting" for the life of the install — the same stale-readout
> defect Phase 5 spent a day chasing in My Work. The stakeholder list joins
> `submissions` instead, so there is no second copy to fall behind. The
> communities mirror keeps its column and its bug; fixing it is a Phase 12
> item, noted here so it is not rediscovered.
>
> (f) **`submissions.community_id` was null on every record ever pushed.** The
> column exists, `PushService` sends it as the batch record's `community`, and
> nothing wrote it. Now stamped at submit from the payload's `community`
> answer — by property name, which is exactly what the server falls back to
> (`submission.community_id or payload.get("community")`), so both ends agree
> on one spelling. Tools opened from a community detail also arrive with the
> answer filled (`/tool/:code?community=`), never overwriting a draft that
> already has one.
>
> (g) **The Hausa checkpoint (6.6) found two live bugs and two content gaps**
> — see `docs/l10n/README.md` for the full record. Fixed here: `intl` 0.20
> ships no `ha` date symbols and `DateFormat` does not fall back, so community
> detail, the wizard review step and **every `date` field in every tool** threw
> `ArgumentError: Invalid locale "ha"` mid-build (now `core/utils/app_dates.dart`,
> composing from ARB month names); and `SyncStatusChip` overflowed a card by
> 62 px because "Sent" is *An aika* at 175% (now `Flexible`). Not fixed here
> because they are backend content, and they are the largest outstanding
> M-SYS-040 item: **283 of 283 option labels and 302 of 302 document
> label/help/title strings carry no Hausa.** Both reach handsets over existing
> streams with no app release. The review packet a native speaker needs is
> `docs/l10n/hausa_review.csv` (`tool/l10n/review_packet.py`); **no
> first-language speaker has signed off on any Hausa string yet**, including
> the ones this phase added. The layout half is now automated:
> `test/widgets/hausa_layout_test.dart` boots the real app in Hausa at
> 360 × 640 and fails on overflow — but it measures with a test font, so it
> catches the 62-px class of break and not the 6-px one (Phase 3B gotcha 4).
>
> (k) **On-device verification, 2026-07-28/29** (API-35 emulator against
> docker-dev, project "Dashboard Demo"). Confirmed on hardware: community
> pre-link from a community's tool shortcuts (MOB-05 *and* MOB-07); the
> quadrant card deriving live and re-deriving on a flip (High/High → Key
> Players, High/Low → Keep Satisfied); the Others companion appearing on tick
> and storing `others:Friday radio jingles`; the stakeholder on the community
> list with quadrant filter chips and live counts; the sync chip moving
> Waiting → Sent by itself (the joined state, no stale readout); the
> submission reaching the server **with `community` stamped** where every
> older record has null; the server's own materializer deriving
> `q2_keep_satisfied` — the same quadrant the device showed; the read-only
> sheet on a sent record offering no edit; MOB-07's completed-by prefilled
> "Amina Yusuf" from the session; and Hausa rendering a date ("An tsara 28
> Yuli 2026") on the screen that used to throw.
>
> The **adaptive reason prompt is verified on device too**, in both
> languages — but not through the UI dump, which structurally cannot see it:
> Flutter hands a text field's label to Android as `hintText`, the uiautomator
> XML has no column for hints, and FLAG_SECURE makes screencap a black
> rectangle (Phase 3B gotcha 3/c). It was read from the **widget tree of the
> running app** instead, over the Dart VM Service — `flutter run` attached,
> then `tool/durability/widget_tree.dart`, which is new and exists for exactly
> this class of question. Walking the four combinations against the production
> document gave, in English: Reason (nothing answered, and with one level
> answered — no quadrant is claimed early) → *Why they are key* (H/H) → *Why
> they are influential* (H/L) → *Why they are interested* (L/H) → *What you
> noticed* (L/L); and in Hausa the same four as *Dalilin da ya sa suke da
> muhimmanci / … tasiri / … sha'awa / Abin da ka lura da shi*, which also
> proves the hook resolves through the ARB rather than hardcoding English.
>
> The **withdraw-and-edit window is verified on device** too, by
> `tool/durability/stakeholder_edit.sh` (new, re-runnable): capture a
> stakeholder in airplane mode → the list offers "Change this" and says why →
> the withdrawn draft reopens carrying its answers → correct it (Keep Informed
> → Monitor, new reason) → re-submit → reconnect → the queue drains on its own.
> The claim that matters is checked against the **server**, not the screen,
> because the device shows one row either way: after the round trip the server
> holds **exactly one** submission for that person, carrying the corrected
> `interest_level` and the second reason. The correction did not fork the
> record.
>
> **Still not provoked on device:** the other half of the rule — that
> withdrawal is *refused* once a batch number is stamped. Batch forming and
> sending are milliseconds apart, so the race cannot be hit by hand; it is
> covered in `test/core/stakeholder_repository_test.dart`.
>
> **The run also found a live first-run defect, fixed separately** (commit
> `39bbad3`): the sync gate screen drove the streams from its own copy of the
> sequence and that copy had three of four, so `pullCommunities` never ran on
> a first run and every community picker came up empty until the app was next
> relaunched. Second copy of a list, not a logic error. The gate now renders
> from `InitialSyncService.steps`.
>
> (h) MOB-07 needed no new capture code: `card_list` from Phase 3B already
> carries a resource. `test/widgets/mob07_slice_test.dart` drives the
> production document to prove it, plus the completed-by prefill and that a
> *corrected* completed-by survives a resume — the prefill only ever fills a
> blank.
>
> (i) **Contract inconsistency for the backend, found while wiring 6.2:** the
> web API's `EngagementStrategy` enum (`awareness`, `media`) does not match its
> own refdata seed (`awareness_sensitization`, `media_engagement`), which is
> what mobile must store. Ingest is unaffected (`_apply` assigns the list
> verbatim), but `StakeholderInputSerializer`'s `ChoiceField` would reject a
> mobile-captured stakeholder on any web edit that re-sends the field.
>
> (j) **The APK size gate was measuring the wrong artifact** — found running
> the invariants checklist, which is the first time it has been run by hand
> (the repo has no remote, so CI has never actually executed). `flutter build
> apk --release` produces one fat APK carrying all three ABIs: **71.5 MB**,
> which would have failed the 40 MB budget on the first CI run and every run
> after. A handset installs exactly one ABI, and those are 21.5 MB (armeabi-v7a),
> 25.2 MB (arm64-v8a) and 27.1 MB (x86_64) — comfortably inside M-NFR-006,
> which is about what a worker downloads over a metered connection. The gate
> now builds `--split-per-abi` and checks each. A budget measured wrong is
> worse than one not measured: it teaches everyone to ignore the red.
>
> The **budget itself was relaxed with it** (Salim's call, same day): 40 MB is
> now a reported target that raises a warning, and only a **150 MB** per-ABI
> ceiling fails CI. A hard line at 40 MB fails on ordinary per-phase growth
> while saying nothing about whether the download got worse. At 150 MB the
> ceiling is a catastrophe backstop rather than a bloat gate — it stops a
> debug artifact or an unpacked asset tree, not a stray 50 MB blob — so the
> real defence is the warning plus 12.2, where the judgment call belongs with
> a person at release. See the note under the invariants checklist.

| # | Task | Traces to |
|---|---|---|
| 6.1 ✅ | MOB-05 capture: community picker (project-scoped), person fields, two `BigSegmented` controls (Influence/Interest High-Low) with **live derived quadrant card** (label + colour, reason prompt adapts) | M-MOB05-020, FR-M-012 |
| 6.2 ✅ | Engagement strategy multi-select tiles + Others text companion | M-MOB05-030 |
| 6.3 ✅ | Per-community stakeholder list with quadrant filter chips; edit own until approved | M-MOB05-040 |
| 6.4 ✅ | MOB-07 resource rows: add-card pattern (type, available, status segmented, description, location, owner, plan); completed-by auto-fill | M-MOB07-010/020 |
| 6.5 ✅ | Quadrant derivation unit tests matching server truth table | M-MOB05 contract |
| 6.6 ✅ | **Interim native-Hausa review checkpoint** of all strings + option labels shipped so far (core reusable strings stabilize here; Hausa runs ~20% longer — catching layout breaks now avoids P12 rework) | M-SYS-040 |

## Phase 7 — MOB-09 Needs Assessment + MOB-10 Prioritization ✅

> **Built 2026-07-29; closed 2026-07-31** after the invariants checklist and a
> full on-device re-verification (358 tests green; `analyze --fatal-infos` clean,
> ARB parity 275 keys, release APKs 21.7 / 25.4 / 27.3 MB per ABI — +0.2 MB on the
> Phase 6 baseline, well inside the 40 MB target). The gap between those two dates
> is the honest part: the code was done on the 29th, but the phase was not — see
> (r) through (v). Both documents already rendered on the Phase 3 framework,
> so — as in Phase 6 — the phase was the things a published document cannot
> say: two shared *rules* (deficit scoring, need ranking) that the server also
> implements, and two shells that had to grow. Deviations and findings:
>
> (a) **A fourth seam, keyed on the contract rather than on a tool.**
> `ComputedRule` sits beside the three Phase 6 seams and is registered against
> a `rule` **id** (`needs_scoring_v1`) instead of a tool code, because that is
> what the document names. Two tools that name the same rule get the same
> behaviour for free; an id this build does not know keeps the honest read-only
> tile rather than crashing or guessing. It carries a `blocker` (a requirement
> no JSON Schema can state) and an `isSatisfied` (the payload-only half of it),
> and `computed` graduated from its "available soon" tile here.
>
> (b) **The confirmation is the payload, not a flag.** Section H stores the
> ranking the worker read, and is unfinished whenever what is stored differs
> from what the answers now imply. One comparison gives three behaviours: a
> fresh assessment must be confirmed once, an A–G edit that changes the picture
> demands re-confirmation (FR-M-013's alternate flow), an edit that changes
> nothing is silent. It also survives a kill, which a transient flag would not,
> and it needs no device-only key in the payload.
>
> (c) **Nothing derived is written without a person reading it.** The server
> re-scores every assessment on approval and flags `score_mismatch` when its
> numbers differ from the device's, so the figure mobile sends has to be one a
> worker actually saw. A score that re-derived itself into the payload in the
> background would be a number nobody had read, defended by a flag nobody could
> explain.
>
> (d) **A blank assessment is not a zero assessment.** Two rules read "nothing
> selected" as the gap itself, so an untouched form already scores WASH at 2/10
> and would present it as the community's worst problem. The scorer therefore
> reports `answeredIndicators`, and Section H says "answer the sector sections
> first" instead of naming a priority. The server behaves identically, so the
> numbers never diverge — this is about not lying to the worker.
>
> (e) **Exact arithmetic, not "integer math".** The task said integer; the spec
> has quarters (the sanitation ladder) and arbitrary fractions (a school-status
> share of k/n), which no fixed-point scale represents. Scores are carried as
> reduced `Ratio`s and become doubles only at the payload edge, so the ranking
> — which decides what a community is told to fix first — cannot turn on
> accumulated float error. Ties break on canonical sector order because Dart's
> sort is unstable where Python's is stable.
>
> (f) **Three cross-repo defects, none of them mobile's, all documented in
> `docs/BACKEND_SCORING_FIXES.md`** with a re-runnable command as evidence for
> each. Briefly: `school_status` is published `select_one` but scored as a list,
> so the server's education deficit is the same for every answer *and*
> `score_mismatch` fires on healthy records; `IMPROVED_WATER_SOURCES` uses codes
> (`piped`, `sachet`, `bottled`) the published option list never emits;
> `priority_sectors` says `livelihoods` where the sector keys say `livelihood`,
> silently disabling MOB-10's third tie-break. Mobile ships **faithful copies**
> in all three cases so device and server agree today, and the fixes reach
> handsets with no app release (reference stream, schema stream, server-side
> arithmetic respectively). Same discipline as Phase 6's `EngagementStrategy`
> mismatch: copy the contract, raise the defect, never fork quietly.
>
> (g) **The corpus did not catch (f) and could not have.** Every vendored
> fixture uses codes the published option lists cannot produce (`piped`,
> `sachet`, `vendor`, `surface`, and lists where the document sends a string).
> A golden corpus proves two implementations agree; it says nothing about
> whether either matches the data the documents actually emit. The mobile-side
> tests now pin the realistic-code behaviour separately, so the day the backend
> fixes a constant, a test says so.
>
> (h) **MOB-10 needed a fifth hook, and it is deliberately not per-write.**
> `CaptureAugmentation.onSectionComplete` fires when the worker leaves a
> validated section — the moment MOB-10 seeds one need per priority of the
> assessment just picked. Synchronous, and everything it needs is loaded once in
> `prefill`: a hook on every write would have put an await in the autosave path,
> which is how sync stalled for a whole process in Phase 5, and a tool that
> answers questions on a worker's behalf should do it at a moment the worker
> chose rather than mid-sentence. `CaptureAugmentations` became a **factory** in
> DI for the same reason — the MOB-10 augmentation caches per-capture state, and
> no augmentation may outlive its session.
>
> (i) **`step_per_item` graduated, and the wizard's step list is now derived
> from the answers.** A section holding such a repeatable expands to one step
> per item plus a step that reviews the set — which is where a need is added,
> and where MOB-10's ranked result hangs off the field via `below`. Section
> index and step index stopped being the same number, so the review step's
> jump-edit maps through `sectionStart`. A removed item shrinks the plan, so the
> wizard re-enters at the position that item vacated instead of a step that no
> longer exists.
>
> (j) **`reference` over `entity: submission` is answerable now**, tool-scoped
> and storing the **client_uuid** even when a server id exists: the server
> remaps a client_uuid on ingest but cannot resolve an id the device does not
> have, and the whole point is prioritizing an assessment captured an hour ago
> with no signal since. Drafts are excluded — a half-filled assessment's scores
> are not the ones being prioritized. Options read as community + ISO date,
> because a client_uuid means nothing to a worker.
>
> (k) **One shell bug found by the rule seam, and it predates this phase.** The
> Section Hub called a section "Not started" whenever it held no *answers* —
> so Section H, whose only outstanding work is confirming a derived ranking,
> refused Submit for ever while the one screen that could explain why claimed
> there was nothing there. `FormSession.isStarted` now counts a pending rule as
> work in progress. The three shells also gate on `session.issues` rather than
> `validator.issues` directly, so a rule cannot be enforced in one shell and
> forgotten in another when a document changes mode on republish.
>
> (l) **`MOB-09` marks nothing required but `sections`,** so seven of its eight
> sections read "complete" on an empty form. That is the document's own
> definition and mobile does not override it; flagged for the backend in the
> same note as (f).
>
> (m) **Verified on hardware 2026-07-29 (API-35 emulator vs docker-dev), and
> the headline is a non-finding:** the drag *does* reorder under a real
> gesture. `tool/durability/needs_ranking.sh` (new, re-runnable) confirms the
> whole override path on device — one slow swipe on the handle reorders,
> `final_ranking` reaches the payload (proved by the restore action appearing,
> not by the row order, which would only show the list animated), and Done then
> refuses with "Say why you changed the order" on the offending field. The
> widget test's need for a ten-step gesture is a `tester.drag` artefact, not the
> gesture-arena problem it looked like. **The scare was worth having, and the
> way it nearly misled is the lesson: `adb shell input motionevent` cannot
> compose a gesture across invocations** — each call is its own process, so the
> MOVEs never join the DOWN's pointer stream and Flutter drops them. A stepped
> injection reordered nothing and read *exactly* like a real arena failure.
> Prove the injection works before believing anything about the app; this is the
> same shape as reading two on-screen numbers and assuming both were live
> (Phase 5). Also confirmed on device: `completed_by` prefilled from the session
> into MOB-09's **group** shape ("Amina Yusuf"), and Section H's eight-section
> hub scrolls, so Section H is below the fold on a phone.
>
> (n) **A real Phase 7 defect, found only on device: a capture made with no
> project active became unreachable.** A submission is stamped with whatever
> project was active when its **draft** was created, and that can be none — the
> project chip read "No project selected" during a run, and the assessment
> captured in that window then vanished from MOB-10's picker the moment a project
> *was* chosen, with no error, just an empty list. It stranded exactly the case
> the client_uuid link exists for. Both `submission` and `community` reference
> pickers now admit a null project alongside the active one (null is not
> *another* project's data, so M-SYS-010's isolation is intact), pinned by a
> test that fails without the fix. **Why no test caught it:** every fixture
> stamped a project, because that is what a correct run does — the trap needed a
> device that had been in a lapsed state. Why the project lapsed at all is
> **unexplained**: selection persists correctly across a force-stop when tested
> directly, so something between provisioning and that run cleared or
> invalidated it. Worth chasing before Phase 8.
>
> (o) **The offline MOB-09 -> MOB-10 chain passes on the device and fails on the
> server, for a backend reason (D4, the worst of the four).**
> `tool/durability/needs_to_prioritization.sh` captures both tools in airplane
> mode: the assessment queued seconds earlier IS offered in the picker, its
> identified need seeds a step of its own, and the ranked result shows the score
> the shared rule requires. But `materialize_prioritization` resolves the link by
> matching **`NeedsAssessment.id`** — a value no device can know, since that row
> is created *by* materialization and no pull carries it. Proved by trying all
> three identifiers a phone has: client_uuid → no match, remapped submission
> server_id → no match, NeedsAssessment.id → resolves. So every mobile
> prioritization is stored detached, `sector_normalized` is `{}`, and MOB-10's
> sector tie-break is silently dead — which subsumes D3. It fails quietly, since
> the reference is present and truthy. `id_map` cannot save it: mobile consumes
> it but the Submission server id does not resolve either.
>
> (p) **The last server-side check is BLOCKED, and not by Phase 7.** After the
> chain the outbox held three records that would not drain, and the on-device
> sync log was **completely empty** — the unresolved Phase 5 defect, verbatim
> ("no log entry is written at all, so runs are not reaching the log"). A
> relaunch, the documented workaround, did not clear it either. Sync demonstrably
> works sometimes (one assessment reached the server during these runs), so this
> is a flaky trigger rather than a regression. D4 was therefore established by
> querying the server directly rather than by watching a record arrive; the
> scenario's assertion stands as the regression test for when both are fixed.
>
> (q) **Two harness facts a dump cannot show, both already in the gotchas and
> both hit again here.** A ranking row is ONE merged semantics node whose label
> is the badge and the sector joined by a newline (`content-desc="1&#10;WASH"`),
> so searching for a bare sector name finds the *score bar* above instead and a
> script silently measures a list that never reorders — hence
> `tool/durability/rank_rows.py`. And `override_justification` is invisible in a
> dump entirely, because Flutter hands a text field's label to Android as
> `hintText`: only its blocking message can be read, which is why the last
> assertion is the message and not the field.
>
> (r) **Closed properly on 2026-07-31, and closing it found one more defect of my
> own.** Running the invariants checklist by hand — which is the whole point of
> having it, since CI has never executed here — caught Section H **borrowing the
> sync status palette**: `statusPending` amber for "confirm the priorities" and
> `statusSynced` teal for "Priorities confirmed", plus `statusAttention` red for
> the worst sector's bar and its Priority-1 chip. None of those is a sync state.
> Phase 6 hit exactly this and built a *separate* quadrant palette rather than
> borrow, with the reasoning written into `app_colors.dart` ("the four status
> colours above mean one thing everywhere in the app"); Phase 7 borrowed anyway.
> A teal "Priorities confirmed" card reads at a glance as *sent to the server*, on
> a record still sitting in the worker's hand as a draft. Fixed with an advisory
> pair (`noticeAction` violet / `noticeSettled` slate-blue) and — for the bars —
> **one colour for every bar including the worst**: a bar already encodes magnitude
> in its length, so colouring the longest one differently says nothing the length
> has not, and the worst sector is marked by its chip, its heavier label and a
> darker percentage. Words and weight, never colour alone (M-SYS-041). It slipped
> through because I ran the checklist myself and mislabelled my own output as
> clean when there were hits in it — the check is only worth as much as the reading.
>
> (s) **The on-device evidence was re-taken from scratch, because the first pass
> had gone stale.** The APK on the emulator predated the D1/D2/D3 fixes by ~16 h
> and the published MOB-09 document changed *after* those runs — `school_status`
> is now `select_multi` + tiles, a different control from the dropdown the device
> had actually rendered. So the earlier `SCORE_MISMATCH False` was a valid result
> for code that no longer shipped. Emulator rebooted, reprovisioned on shipping
> code, all four scenarios re-run green. That run is also the first end-to-end
> confirmation of the five cross-repo fixes on hardware: `LINK_RESOLVED True`
> (D4, was `None`), `sector_score 0.375` (D3, was `0.0`), `SCORE_MISMATCH False`
> with both maps identical (D2), and both records reaching the server at all (D5).
>
> (t) **Two harness defects fixed on the way, one of them serious.** `unlock`
> entered the PIN, slept 3 s and `return 0`-ed **without checking it had worked** —
> so a tap that missed left the app on the PIN screen while the helper reported
> success, and every later step failed complaining about a missing label, which
> describes the symptom and not the cause. It cost two runs before the pattern was
> obvious. It now verifies Home, retries once via a relaunch, and fails loudly.
> The retry deliberately does **not** press the pad's Delete key: that key is only
> English by accident (Flutter ships no `ha` MaterialLocalizations), so a scenario
> that left the app in Hausa cannot use it — a fresh launch always gives a fresh
> pad. `enter_pin` also matched digits as *substrings*, so `1` could tap any label
> containing a 1; it uses `--exact` now, the same fix as "No" matching
> "Non-functional".
>
> (u) **What Hausa on hardware actually showed.** Zero overflows across Section H:
> the explainer sentence, both notice cards, and four drag rows rendered at the
> device's own font metrics. Two things worth writing down. The tool **tile** is
> localized ("Bukatun Al'umma") while the section labels *inside* stay English,
> because those come from the document and MOB-09 publishes every `ha` string
> empty — the open M-SYS-040 **data** gap, not a layout fault. And the walk ends on
> a full-screen capture route with no shell, so switching the language back has to
> go through a relaunch; a single BACK lands on the section hub, where the Settings
> tab does not exist.
>
> (v) **One ANR seen and ruled out as environmental, with evidence.** A run
> ANR'd with `Reason: No response to onStartJob`. The trace says the main thread
> was `state=S` asleep in `FlutterJNI.onSurfaceCreated`, waiting on the raster
> thread — which was itself blocked in `qemu_pipe_read` inside the **emulator's**
> GLES encoder (`glGetUniformLocation_enc`), a shader lookup that never returned
> from the host GPU. No Dart executing anywhere: *not* the Phase 5 signature
> (main thread running Dart in `PinService._pbkdf2`). It did not reproduce after a
> reboot. Recorded rather than dismissed because of the one genuinely new fact in
> it: the reason names `onStartJob`, so the **WorkManager task did fire** — which
> this plan has said twice has never been observed. Nothing depends on it by
> design, so it stays a note rather than a claim.
>
> (w) The Hausa gate grew MOB-09 and MOB-10 and found two harness traps worth
> keeping: a `wizard` document has a **close** button and a `PopScope`, so
> `pageBack()` finds nothing — pop through the router instead; and
> `scrollUntilVisible(finder.first, …)` throws `Bad state: No element` on a
> finder that matches nothing *yet*, which is precisely the case a lazy list at
> real phone height creates. Also confirmed: MOB-09's section and question
> labels still fall back to English in Hausa, because the document publishes
> every `ha` label as an empty string — the open M-SYS-040 **data** gap, not a
> layout bug.

| # | Task | Traces to |
|---|---|---|
| 7.1 ✅ | MOB-09 sections A–G on the framework (Yes/No as `BigSegmented`, multi-selects as tiles); `completed_by` prefill extended to the group shape MOB-09 publishes | M-MOB09-010 |
| 7.2 ✅ | **ScoringService**: on-device sector deficit scores from the cached weight-set; **exact rational** arithmetic (see (e)); weight-set version stamped; **golden fixtures vendored from the backend repo** by `tool/sync_needs_scoring_corpus.sh` — one corpus, two implementations, byte-for-byte in `test/core/needs_scoring_conformance_test.dart` | M-MOB09-020, AC-M-MOB09-A |
| 7.3 ✅ | Section H: ranked sectors with score bars, top pre-selected, reorder requires justification; A–G edit → recompute + re-confirm. Delivered through the new `ComputedRule` seam (a), with the confirmation stored as payload (b) | FR-M-013 |
| 7.4 ✅ | MOB-10 wizard: step 0 assessment picker (j); one need per step via `step_per_item` (i), three large controls; ranked result screen with badges by the backend's own rank rule; client_uuid link to unsynced assessments | M-MOB10-010/020, FR-M-011 |

**DoD:** an assessment captured with **no network**, scored on device, reaches the
server with the same numbers the worker saw, and a prioritization captured against
it — while it is still unsent — resolves to it server-side. — *Scripted as
`tool/durability/needs_to_prioritization.sh`, which reads its verdict out of
Postgres rather than off the screen. Green 2026-07-31 on the API-35 AVD against
docker-dev:* `SAME_UUID True` · `SCORE_MISMATCH False` with
`DEVICE_NORMALIZED == SERVER_NORMALIZED` · `LINK_RESOLVED True` ·
`sector_score 0.375`. *The three supporting scenarios —
`needs_ranking.sh` (the drag reorders and Done refuses an unexplained override),
`needs_reconfirm.sh` (an A–G edit survives a process kill as a re-confirm prompt),
`needs_hausa.sh` (Section H in Hausa at the device's own font metrics, no
overflow) — are green in the same session.*

## Phase 8 — MOB-11/12 + MOB-02 Screening ✅

> **Deviations and decisions (2026-07-31).**
>
> (a) **All three documents already rendered on the Phase 3 framework**, as in
> Phases 6 and 7 — so the phase was again the things a document cannot say. It
> added **one new seam and one new gate**, and fixed three cross-repo defects.
>
> (b) **The sixth capture seam: `CaptureAugmentation.suggest`** — values a tool
> *offers* for a field, which the worker accepts by tapping. MOB-11 offers the
> community's top prioritized need for its core problem; MOB-12 offers that
> community's tree causes for a row's root causes. **Offered, never written**:
> `prefill` fills a blank the tool is sure about (the worker's own name), while
> this is for everything the tool is only guessing at, and both of these are a
> person's judgement about their own community. Each suggestion carries the
> **whole value the answer becomes**, so MOB-12 can mean "add this to what is
> already there" (a problem has several causes) without the renderer knowing
> anything about it.
>
> (c) **`CaptureAugmentation.blocks`** — a rule the tool carries, mirroring the
> server's own `register_validator(tool_code, fn)` seam, whose comment reads
> "cross-field checks the schema can't express (server mirrors the device)".
> MOB-02's age ≥ 18 is its only user: no relative bound exists in JSON Schema,
> and the contract's `date` widget *does* take a `min`/`max`, which is the trap —
> a fixed bound would look maintained and quietly rot.
>
> (d) **The phone rule needed no seam at all, and closing it fixed two shipped
> tools.** `FormValidator` now derives format from the **widget**: `phone` means
> an NG 11-digit number, `email` means an address. The controls always drew that
> line (`AppTextInput.phone` carries `Validators.ngPhone`) but the **gate** never
> did, so a half-typed number was queued anyway — and `MobilizerScreening.phone`
> is a plain CharField, so it arrived and stayed wrong. MOB-04's and MOB-05's
> contacts inherit the fix; both field contracts say "phone NG-validated".
>
> (e) **A tool's blocker now renders on the field it blames.** The gate counted
> `blocks` but `FieldView` only rendered a `computed` rule's blocker, so MOB-02
> refused a step with nothing on screen to explain it — verbatim the Section H
> bug Phase 7 fixed. Caught by the widget test, one commit after writing the
> comment warning about it.
>
> (f) **The tree visual lives on its own screen, not inside the form** (M-MOB11-020).
> The first cut embedded it under the effects field; it showed a core problem
> several keystrokes out of date, because a form autosaves text **silently** —
> no notify, so the cursor survives. Rather than make every keystroke rebuild a
> long form, the picture became a screen reached by a button and built from the
> draft as stored. It is also what a facilitator holding the handset up to a
> community group actually wants.
>
> (g) **Share-as-image [S] is dropped, at Salim's direction** — not deferred.
> The web already renders and exports the tree, and nothing else in this app
> sends data outward. Recorded in "Deferred by design".
>
> (h) **`suggest` spun the UI thread on the first attempt.** It runs inside
> `build`, so it kicks off its load and asks for a rebuild when the answer
> arrives — and the rebuild calls `suggest` again. With the guard set *after*
> the await, that is an infinite loop: `pumpAndSettle` timed out in the widget
> test, and on a handset it is the Phase 5 ANR signature (main thread executing
> Dart, never yielding). The guard is synchronous and set **before** the await.
> **Generalise: any hook called from `build` that starts async work must decide
> synchronously whether to start it.**
>
> (i) **The role gate refuses at the door rather than hiding the tile.** There is
> no "screen mobilizers" permission in the catalogue and every mobilization
> capture is gated server-side by `edit_community_mapping`, which a field worker
> holds too — so the device uses `review_submissions` as the nearest honest
> marker and **fails open on silence**: an unknown permission set leaves the tool
> reachable. Hiding a tool from somebody the server would accept a record from is
> the worse mistake, and a tool that is simply absent is one nobody can ask about.
>
> (j) **Pictograms per option are all-or-nothing per list** (M-MOB02-020). Keyed
> on the refdata *code*, because that is the stable thing — the label is
> translated and the order is editable, but `ms_excel` is `ms_excel` in every
> language. A list whose codes are not all known renders no icons at all: an icon
> beside four options out of eleven reads as "these four are a different kind of
> thing". Raised with the backend that refdata could carry a `pictogram` key.
>
> (k) **Three cross-repo defects, all backend, all fixed this phase** (write-ups
> with re-runnable evidence in `docs/BACKEND_SCORING_FIXES.md`). **D7** (worst):
> `community` was missing from `required` on both MOB-11 and MOB-12 though both
> field contracts call it required — so a worker could complete a whole problem
> tree without one, and `materialize_problem_tree` then dropped the approved
> record with nothing but a log line. **D6**: MOB-12's `timeline` was published as
> free text where M-MOB12-010 asks for a date picker. **D8**: five of MOB-02's
> eight choice fields bound option lists whose codes the schema `enum` would
> reject, so ten options rendered as humanised machine spellings ("M and e") with
> no `label_ha` reachable. Fixed in the backend at Salim's direction; the general
> test that came with D8 — every document's option-list binding compared with the
> `enum` beside it — is the check that would have caught D1 as well.
>
> (m) **D7's tail closed on 2026-08-01, at Salim's direction:** MOB-07, MOB-09
> and MOB-10 published `community` optional with the same silent-skip
> materializers, and all three now require it, so **all five community-scoped
> tools refuse rather than vanish**. MOB-07's field contract always said
> required; MOB-09's and MOB-10's did not list the field at all, so **both SRDs
> gained the row** (backend `6d97f7c`) — MOB-10's with the qualifier that stops
> it being simplified away again: *not derivable from `assessment`, which may
> itself be unsent*. Mobile holds the rule corpus-wide — *"a document that asks which community
> also requires one"* walks the vendored documents so a sixth cannot arrive
> without it, with MON-04 as the single, reasoned exception (an attendance
> session may have no community, and its materializer stores the record either
> way rather than dropping it).
>
> (l) **A real accessibility defect only a device could find.** With several
> chips the suggestion strip reports one node per chip; with **one** left, the
> framework merged the heading and that chip into a single node labelled "From
> this community's problem tree / Rumours after the last round". A tap in its
> upper half lands on the heading and does nothing — so the last cause silently
> could not be taken, which on device looked exactly like a broken write. TalkBack
> would have announced the same thing as one button. Fixed with
> `Semantics(explicitChildNodes: true)` plus a `header` on the title. **Found by
> dumping the screen after each tap** — the same method as Phase 5's, and the
> third time this project has been caught by merged semantics nodes (Phase 7's
> ranking rows, Phase 6's group clusters).

| # | Task | Traces to |
|---|---|---|
| 8.1 ✅ | MOB-11 guided tree build (core problem offered from the top prioritized need (b); causes/effects + 1 sub-level — the corpus's first repeatable inside a repeatable) and the **vertical tree visual** on its own screen (f). Share-as-image dropped (g) | M-MOB11-010/020, FR-M-014 |
| 8.2 ✅ | MOB-12 problem rows with root-cause chips from the community's local trees, deduped exactly as the server's `root_causes` offer is; category/priority segmented; timeline now a date (D6) | M-MOB12-010 |
| 8.3 ✅ | MOB-02 supervisor wizard on the framework: pictogram tiles (j), the NG-phone gate (d), age ≥ 18 (c), role-gated tile (i) | M-MOB02-010..040 |

**DoD:** a problem tree captured with **no network** reaches the server with both
levels intact, and a problem analysis captured against it — while the tree is
still unsent — carries that tree's own cause text in its rows. — *Scripted as
`tool/durability/tree_to_analysis.sh`, which reads its verdict out of Postgres
rather than off the screen. Green 2026-07-31 on the API-35 AVD against
docker-dev, from a clean provision:* `TREE_MATERIALIZED True` ·
`ANALYSIS_MATERIALIZED True` · `SUB_CAUSE ['Rumours after the last round']`
(both levels survived the nested add-card screen and the server's normalizer) ·
`ROW_CAUSES Parents distrust the vaccine team; Rumours after the last round`
(two chips taken from a tree that was still in the outbox). *The scenario also
force-stops mid-tree and re-opens — `both levels survived the kill` — which is
the invariant checklist's own "kill-and-resume verified for any new capture
surface", on the most elaborate thing this app puts in a draft. The run before
it is the one worth keeping: identical except that the row held one cause,
which is how the merged-semantics defect in (l) was found.*

## Phase 9 — Monitoring tools + Schedule ✅

> **Deviations and decisions (2026-08-01).**
>
> (a) **MON-02 and MON-04 already rendered on the Phase 3 framework** — the fourth
> phase running — so again the work was the things a document cannot say. MON-01 did
> not, and deliberately: it is the **first behaviour class in this app that is not a
> capture**, and the phase's real weight is there.
>
> (b) **Three tables had existed since schema v1 and no code had ever written a row
> into them**: `TrackerRows`, `DipDays`, `MediaIndexEntries`. Phase 9 gives all three
> their first reader *and* their first writer, and each was missing exactly the column
> its job needs — `TrackerRows` carried no `trackerId`, without which the delta payload
> cannot be composed at all. Schema v5.
>
> (c) **`pullInbox` was reading two of four slots.** The server has sent
> `dip_schedule` since backend phase 12 and `tracker_rows` since phase 16; both fell on
> the floor. All four are now applied in the same transaction that advances the shared
> cursor — a commit that saved the cursor without the rows would lose them for good,
> since the server only ever sends deltas.
>
> (d) **MON-01's design, and the one decision everything else follows from: the
> server's base and the worker's unsent delta are stored separately.** `fieldsJson`
> stays exactly what the server sent, because that is what `row_version` refers to;
> `pendingDeltaJson` is what the worker typed; the screen shows the two composed.
> Folding them together locally would look tidier and would destroy the ability to
> re-apply a change onto a refreshed row — which is the whole of M-MON01-030.
>
> A delta carries **only what moved, computed against the base**, so a second edit
> before the first has synced carries *both* changes rather than only the newest, and
> an untouched column can never blank a value somebody else set. An edit that changes
> nothing queues nothing: the server would accept an empty delta and bump
> `row_version`, stealing the base out from under another device's pending edit.
>
> (e) **A stale rejection is never merged.** `STALE_ROW_VERSION` carries the server's
> `current_row`; that becomes the new base immediately (the requirement's "refreshed
> row shown"), the worker's change stays pending and visible, and the sheet names what
> the other person did — without that, they are asked to re-decide with nothing new to
> go on. Re-applying sends against the version the server actually has and **removes
> the failed carrier**, because the server rolled it back entirely: leaving it would
> strand a permanent "could not be sent" in My Work for a record that exists nowhere.
>
> (f) **A delta produces no inbox outcome, so local state is reconciled on read.** It
> is auto-approved server-side the moment it applies, and only outbound transitions are
> streamed — so there is no inbox event to listen for and the batch response is the
> only signal there will ever be.
>
> (g) **"Mine" is an opt-in filter, deliberately loose, and says so on screen.** The
> server ships every row in scope because `responsible` is free text with no user
> reference and there is no Team model anywhere. A guess must never be what decides
> whether somebody can see their own work — an absent row reads exactly like data loss,
> which this project has already been bitten by twice.
>
> (h) **Status colours were not borrowed, and this time it was got right first.**
> Planned/Ongoing/Completed is where an activity has got to; "high risk" is a fact
> about a day; an upload is not a submission. None is a sync state, and M-UI-005 keeps
> those four colours meaning one thing each. Phase 7 shipped this mistake in Section H
> and had to unpick it; here the tracker status chip, the schedule's risk marker and the
> sheet's upload states each use an icon plus a word, and the advisory palette carries
> what genuinely asks for action.
>
> (i) **A real defect the tests found, and the third time for this project.** A tool's
> `blocks` rule on a *child* field lands on a card inside a repeatable, and the card
> list only ever consulted the schema validator — so MON-04's unnamed-attendee rule
> refused Submit with nothing on any card to explain it. Verbatim Phase 7's Section H
> and Phase 8's MOB-02. **Generalise: every time a new rule seam is used, ask which
> widget renders its refusal, and if the answer is "none" that is the bug.**
>
> (j) **The Hausa gate paid for itself the moment `/schedule` joined the walk** — a
> 1.0 px `RenderFlex` overflow at 360 dp, from a settlement name `Expanded` in a `Row`
> beside a chip. Fixed structurally rather than by tuning a dimension: widget-test font
> metrics are not the device's, so a 1 px miss here is a real one there.
>
> (k) **A repeatable's heading now reports the figure that means something for its
> kind.** A growing `card_list` counts (MON-04's running badge, read against the paper
> sheet as people sign); a fixed `preset_items` grid reports **progress**, because 13
> cards exist before anybody has answered one. Per-card ticks mean answered **and**
> valid — a tick that appears early teaches a supervisor to stop reading them.
>
> (l) **MON-04's duplicate assist warns and never blocks**, which is the requirement
> rather than a shortcut ("flags the new card for confirmation"). Two people at one
> venue can share a name and a phone is often the household's, so refusing the row
> would overrule the only person who can tell. Keyed on name + phone **digits**,
> mirroring the server's own `dedup_key`.
>
> (m) **MON-02's report is arithmetic, not a cached response.** The server's
> `compliance` and `open_follow_ups` are derived in its serializer and travel on no
> pull stream, so there is nothing to mirror except the sums. An unassessed area is
> **named**, because three numbers that do not add up to the grid is how a
> half-finished visit reads as a finished one.
>
> (n) **The media slice is a slice, on purpose.** `MediaIndexEntries` gets its first
> writer and `image_picker` is the first new dependency since Phase 2 (BSD-3-Clause,
> licence-checked). No chunked upload, no 500 MB budget, no pruning — 11.2/11.3 — and
> the first of those has no server counterpart to build against anyway. The four calls
> of contract §7.7 each write their result down **before** the next is attempted,
> because none is idempotent by content and step 4 creates a row every time it
> succeeds. Presigned urls are held in memory only: they die in 15 minutes and the
> device is offline for days, so a url read back from disk is dead on arrival. The
> drain runs **after** the batch push and never aborts the run — a 60-second PUT ahead
> of the queue would recreate Phase 5's head-of-line block with a bigger payload. And
> the **wipe destroys the media key**, without which a wiped handset keeps readable
> pages of names and phone numbers.
>
> (o) **Seven cross-repo defects, all backend, all fixed** (D9–D15, written up with
> re-runnable evidence in `docs/BACKEND_SCORING_FIXES.md`). Two are the worst this
> project has found and both were silent: **D10**, a mobile row delta could mutate any
> tracker on the instance — `mon01_row_update` is the one tool_code that skips the
> review queue, so the "proposals need no permission" reasoning did not hold and had
> never been re-examined; and **D13**, the shared inbox cursor could advance past review
> verdicts it never delivered, proved on the old arithmetic (a verdict at 12:00 skipped
> by a cursor landing at 23:00). A verdict is the one thing in that stream a device
> cannot re-derive.
>
> (p) **The attendance-sheet seam did not exist on either side, and Salim's call was to
> build it** rather than defer the paper path. No endpoint a handset could call, *and*
> `uploaded` was a dead end even on a Tier-B instance. Both closed: a device parks a
> sheet with no AI tier and no `manage_monitoring`, and a reviewer either types it in or
> asks the model — either route ends in the same `AttendanceSession` as digital capture.

| # | Task | Traces to |
|---|---|---|
| 9.1 ✅ | MON-01 Implementation Plan (shipped as "My Activities"; renamed in Phase 14): cached tracker rows, row-update sheet (status/comments/dates) → **row-scoped deltas** in outbox; stale row_version → needs_attention re-apply flow (no silent merge) | M-MON01-010..030, FR-M-040 |
| 9.2 ✅ | MON-02 supervision visit: header + 13 focus-area cards (Done/Not-done/N-A + observations + follow-up), progress ticks, own-visit report read view | M-MON02-010..030, FR-M-041 |
| 9.3 ✅ | MON-04 attendance: session header, attendee add-cards, running count badge, name+phone duplicate assist; **paper path: photograph sheet → encrypted media file → sha256 → media_index → upload queue** (digitization is web-side Tier B — mobile ends at the photo) | M-MON04-010..030, FR-M-042 |
| 9.4 ✅ | MOB-13 My Schedule: DIP day list (settlement, transport, landmarks, meeting point, targets) from reference stream, read-only. Day shape per contract §7.5: distance and travel time are **two fields** (`distance_from_meeting_point`, `estimated_travel_time`) — the old combined `distance_time_from_takeoff` key is gone (no mobile code read it, so nothing to migrate); render both, or join them for one line | M-MOB13-010, FR-M-022 |

**DoD:** a tracker row edited with **no network** reaches the server as a row-scoped
delta and applies to the live document; a second edit made against a row somebody else
has since changed comes back `STALE_ROW_VERSION`, shows the refreshed row, and the
re-applied change then lands on the new version — no silent merge at any point. —
*Scripted as `tool/durability/tracker_row_delta.sh`, which reads its verdict out of
Postgres rather than off the screen. **Green twice in a row on the API-35 AVD against
docker-dev, 2026-08-02**, from a clean provision on Phase 9's code:* `FINAL_STATUS
ongoing` · `FINAL_VERSION 3` (v1 → the web edit's v2 → the re-applied delta's v3) ·
`CHANGES 3` · **`SYNC_SOURCED 1`** — exactly one delta from the device, which is the
assertion that would catch a duplicate no other check could see. The stale leg is
checked mid-run against the server too: after the collision the row is still at v2
with no sync-sourced change at all, so the refused delta demonstrably did not apply.

**MOB-13 confirmed on the same device**: My Schedule renders its days with the ward
name resolved out of the reference mirror (the geo-uuid join works), the team code,
and only the target that carries a number — the "a row of zeros is not a plan"
decision behaving as intended.

**Six of the seven failures on the way were the harness, and one was worth the whole
exercise.** In order: the seeded row was `rows[0]` of a tracker that already existed,
so the run edited somebody else's row at v7 and asserted arithmetic that was never
true (it now *appends* a uniquely-named row and reads its version rather than
assuming it); the comments box was addressed as input #1 when the sheet has exactly
one (the two date fields look like inputs and are tappable containers, so they are not
`EditText` at all); the Implementation Plan is pushed above the shell, so reaching for the bottom
nav while it is open finds no tabs; the MON-01 tile sits below the fold under
Monitoring and has to be scrolled to *every* time, not only the first; `Save update` is
the last widget in a scrolling sheet, so its node centre can sit under the gesture nav
bar and the tap lands on the system bar while `ui_screen` cheerfully shows the button;
and `try_reveal` wrapped `ui_reveal`, which ends in `fail` → `exit`, so `|| return 1`
could never fire and the run simply stopped mid-way with status 0 — the exact trap
`tree_to_analysis.sh` already warns about, re-walked into.

**The one that mattered: a lazy list is invisible to a dump below the fold.** Four runs
read as "the row never synced" when the server log showed every stream pulling
normally and the inbox cursor already at the tracker's latest timestamp. `ui_wait`
sees only what `ListView.builder` has built, and the newly-added row sorts last
because nothing is pending on it — so the row this scenario had just created was
precisely the one guaranteed to be off-screen. **Generalise: against a lazy list,
`ui_wait` cannot distinguish "absent" from "not scrolled to", and the difference reads
as data loss.** Reveal, never wait. The same mistake then reappeared in the
confirmation step, which is why the save is confirmed by *the sheet closing* — an
unambiguous signal needing no scrolling — with the substance checked against Postgres
at the end.
**Two invariant readings worth recording rather than glossing.** (1) The APK grew
+0.4 MB on one ABI, which is a dependency's native code and not Dart — the first time
that has happened. (2) *"No capture flow gained a network call"* held in behaviour —
`AttendanceSheetScreen` only writes to the vault and the database, and the only caller
of `drain()` is the sync engine — but the screen held an `AttendanceSheetService`,
which owns an `ApiClient`. Nothing in a capture flow could reach the network through
the methods it called, and the *coupling* was nonetheless weaker than the invariant's
spirit. **Now split** (`AttendanceSheetQueue` / `AttendanceSheetUploader`), and split
into two **files** rather than two classes, because that is what changes the kind of
claim being made: the invariant is a property of the import graph instead of a property
of today's method bodies. The capture half does not import `api_client.dart`, so a
screen holding it *cannot* reach the network rather than merely not doing so, and a
method added there later cannot break the rule by accident — the tool to break it is
not in scope. A test asserts it on the files' import lines, and was checked by putting
the import back and watching it fail.

> That test got written twice. The first version searched the whole source for
> `api_client` and failed on the doc comment that explains the rule — it asserted that
> a *sentence about* the coupling was the coupling. Match structure, not prose.

**Where Phase 9 actually stands (2026-08-03, third pass — everything below is now
done).** The DoD is green on
hardware twice and MOB-13 was checked on the same device.

1. **The camera path has now run, on a Samsung Note 20 Ultra against docker-dev over
   `adb reverse` tunnels for both the API (8000) and MinIO (9000).** Two photographed
   sheets went the whole way — stored, uploaded to object storage, confirmed, parked —
   and both are `AttendanceExtract` rows in `uploaded` on the server, their ids written
   back into the device's media index. **It was worth doing: four separate defects were
   waiting there and not one of them was reachable from a test.** The route was wrong
   and failed as a CSRF 403; the PUT sent a `Stream` object storage would not take; the
   paper card rendered only when the field it needed was already filled; and a drain
   failure was swallowed whole. The second sheet had already burned five retries against
   the bad URL and recovered by itself once the URL was right — the backoff ladder is the
   one piece of this that needed no help.
2. **MON-02 and MON-04 have been walked in Hausa on an OEM handset** — an **Infinix
   HOT 40 Pro (X6837)**, which is the device class this verification was always meant
   for, running XOS with its own system font rather than Roboto.
   `tool/durability/mon_hausa.sh` (the Phase 9 counterpart to `needs_hausa.sh`)
   is **PASS**: MON-02's
   three sections and MON-04's two render end to end with **zero** overflow messages,
   and the paper card both appears on a blank form and refuses a nameless photograph
   in Hausa. It also passes on the emulator, so the script is not device-specific.
   The 6-px class of break Phase 3B warned about is now **closed**, not merely
   narrowed.
>
> **The zero was checked before it was believed.** A `logcat` that cannot be read
> produces exactly the same zero as a clean run, and three times this phase an
> observation about the app turned out to be an observation about the instrument. So:
> logcat was confirmed readable (10,431 lines) and confirmed to carry Flutter output,
> then Flutter's exact wording (`A RenderFlex overflowed by 12 pixels on the right.`)
> was injected with `adb shell log` and the detector was watched finding it. Only then
> did the pass count. **Prove the detector before trusting its silence.**
3. **The `AttendanceSheetService` coupling is now done** — split into
   `AttendanceSheetQueue` (capture side, no `ApiClient`) and
   `AttendanceSheetUploader` (sync side), in separate files, with a test on the
   import lines that fails if they are merged back. See the invariant note above.
4. **`onSectionComplete` in `sectioned` mode is settled as a documented limit** —
   decided, not deferred. The hook fires in `wizard` mode only, and the reason is
   structural rather than incidental: a wizard has a **gate** (`WizardShell.validate`
   runs once, at the moment the worker commits to leaving a step), so "finished and
   moving on" is a real event. A hub has no such moment — sections open in any order,
   leave by BACK, and may be reopened any number of times. The only signal on return
   is `FormSession.touch`, and firing on that would turn the hook from "is finished"
   into "was looked at", so MOB-10 would seed one need per priority *again on every
   visit*.
>
> Written in three places a reader would actually be standing — the declaration
> (`CaptureAugmentation.onSectionComplete`), the dispatcher
> (`FormSession.sectionComplete`, which says it has one caller on purpose), and the
> hub's return path, where the tempting one-line "fix" would go — and **pinned by a
> test**, because a comment saying "this does not fire" is indistinguishable from a
> hook that quietly broke. `section_hub_test.dart` installs a spy augmentation through
> the real composition root, completes a section, and asserts zero calls; it also
> re-opens the section, which is the case that would bite hardest. Checked by wiring
> the hub to fire it and watching the test fail, so the zero is not passing because the
> spy was never connected.
>
> Anyone who does need it in `sectioned` mode should give the hub a **real completion
> edge** — fire once when a section first becomes valid, never again unless it goes
> invalid — rather than calling it from the return path. That changes MOB-10's
> behaviour, which is exactly why it stays a decision.

> **The Sync log was never broken.** It read as empty on both devices for most of a
> day and three explanations were drafted before the screen was looked at properly:
> `uiautomator` switches an attribute's delimiter to `'` rather than escape a `"`
> inside it, and every diagnostics line carries JSON. `find_node.py` matched only
> `"…"`, so those nodes were invisible to the entire harness — not mis-read, absent.
> The screen was full the whole time. **When a tool reports nothing, suspect the tool
> before the subject**; this is the second time this phase that an observation about
> the app turned out to be an observation about the script reading it.
>
> The third came an hour later. MON-04's blank-title notice was called a defect —
> "a SnackBar that vanishes in a second" — because a dump taken after a 2.5 s sleep
> could not see it. `ui_dump` is itself a ~2.5 s instrument: uiautomator writes the
> tree to `/sdcard` and it is `cat`-ed back over adb. Timestamping the dumps showed
> the notice present at 5.0 s and gone by 7.4 s, which is a textbook 4 s SnackBar.
> **Never put a settle sleep before a dump of something transient — the dump is the
> settle.** Both `ui_dump` and the walk now say so where the next person will look.

This note went missing once already: the edit that was meant to add it did two
replacements and only the first was asserted, so the second silently no-op'd and the
commit went out describing something that was not in the file. The golden-fixture
lesson from Phase 8 applies to prose as well as to code — **assert every replacement,
and read the file back.**

## Phase 10 — Campaign capture (Reporting addendum) ✅

**Goal:** FR-M-050/051 complete — the DIP execution loop the Mobilization
component deferred, captured on device and accepted by the server first time.

> **Deviations and decisions (2026-08-03).** 531 tests (from 440), analyze clean,
> ARB 392/392, APKs 22.3 / 26.1 / 28.0 MB — **flat**, because this phase added no
> dependency and the two documents were already published.
>
> (a) **Both documents already rendered on the Phase 3 framework — the fifth phase
> running — with one exception, and the exception is the phase's real UI work.**
> `counter_sequence` fell back to a card list: a documented fallback that captured
> the right payload in the wrong shape. A tally is not a list of things a worker
> returns to and edits; it is one number per house, taken at the door, standing up,
> walking eighty compounds. So it graduated into one household per page, two 72 dp
> steppers (deliberately above the 48 dp floor — the one control used one-handed at
> walking pace in sunlight), `n` **assigned rather than typed** so the sequence
> cannot grow a gap or a duplicate, and a running-totals bar that never scrolls
> away. `highest + 1`, not `length + 1`: no path in this surface can tell them
> apart, but a *resumed* draft whose households run 1, 2, 5 must offer 6, or a
> reviewer comparing device to paper finds two different "household 4".
>
> (b) **The seven cross-checks are one shared rule set with two implementations**,
> the ScoringService arrangement again, and for the same reason: the server runs
> them at ingest (§7.4), so a laxer device sends a finished tally to be `rejected`
> for something catchable while the worker was still in the settlement, and a
> stricter one blocks a record the server would have taken. **Ported from
> `crosschecks.py`, not from the corpus**, which caught four rules no fixture
> reaches — a `bool` must not coerce to a counter (`int(True)` is 1), an absent
> vials figure reads as 0, a blank vaccine code is named "this vaccine" rather than
> "unknown", and zero counts as *answered*. The label fallback nearly went wrong:
> the server writes `str(row.get("household_number") or i + 1)`, and Python makes
> `""` falsy but the string `"0"` truthy, so the obvious port — stringify, then test
> falsiness — collapses `0` and `"0"` and mislabels one of them.
>
> One deliberate divergence, in its own test group so it cannot be misread as
> parity: this engine is **total** where the reference raises on a structurally
> wrong payload. Matching would mean throwing between a worker and the Submit
> button with a day's work behind it. The schema validates first, so it guards a
> dead branch either way.
>
> (c) **Two new seams.** `advises` is the deliberate twin of `blocks`: `blocks`
> states rules the server also enforces, `advises` states ones it does not, and an
> advice is **never counted by `toolIssuesIn`**. "Revisit due" is programme
> guidance — the server's `_revisit_summary_for_day` counts identified against
> resolved and never looks at a date — so a device refusing on it would turn away
> work the server accepts, which is the divergence this phase exists to prevent,
> pointing the other way. If an advisory rule ever needs to block, it belongs in
> the shared engine and in `crosschecks.py` **on the same day**. `hiddenByTool` is
> the second, named apart from the document's own `render.hidden` because it comes
> from code via `adapt`; it is a *rendering* decision only, so a hidden field is
> still validated and cannot smuggle a required answer past the gate.
>
> (d) **Five of REP-07's nine identifiers are not the worker's to give.** State,
> LGA, ward, settlement and team come from the DIP plan and the server re-derives
> them on approval. Rendered as boxes they invite somebody standing in the sun to
> type five values that are silently overwritten — and to wonder afterwards whether
> they got them wrong. They are hidden, with a **read-only plan card** under the day
> picker instead: it exists so a worker can confirm they picked the right day, which
> is the one identifier decision that *is* theirs. `state` and `lga` are not
> written at all, because §7.5 does not give a day either one and walking up the geo
> tree would be inventing data the record does not need.
>
> (e) **10.2's "end-of-day wizard" was deliberately not built.** out_of_house,
> zero_dose and surveillance already render from the published `sectioned` document
> as plain groups, and their counters are typed at a table rather than at a door, so
> the document's choice of a keypad over a stepper stands. A wizard shell over a
> `sectioned` document would have been fighting the contract to satisfy a word in
> this plan. What 10.2 actually needed was the **live vials balance**, and it asks
> the engine rather than comparing the numbers again — a card doing its own
> `used + returned > received` would be a third implementation free to drift from
> both, and a live figure that disagreed with the gate teaches a worker the refusal
> is arbitrary.
>
> (f) **A rule seam shipped a refusal no widget rendered — for the FOURTH time.**
> `counter_sequence` had no issue rendering at all, so a violation refused Submit
> with nothing on the household page. Verbatim Phase 7's Section H, Phase 8's
> MOB-02 and Phase 9's MON-04 card. The standing question — *every time a rule seam
> is used, ask which widget renders its refusal* — was written down in Phase 9 and
> still did not fire. It may need to be a test rather than a habit.
>
> (g) **Server errors are matched on the full path, never the property plus an
> index.** `children_immunized` occurs under both `households` and
> `vaccine_accountability`, so a property-only match puts a household's error on a
> vaccine row — which looks right in every test that has only one container.
> And a rejection carrying one of **our own** cross-check codes is written to the
> sendable Sync log at error level: the two implementations have drifted and the
> cost landed on somebody who finished a round and lost it. Codes only, never paths
> or values — a report that tripped `_sanitize` would be dropped exactly when it
> was needed. Agreement is silent, and so is a rule only the server has.
>
> (h) **`pruneInPlace` now runs on every write, so contract §6 holds continuously
> rather than at the boundary.** `FormValidator.prune` cleared hidden answers at
> `submit()` — *after* the gate — so a worker who answered "Revisited: yes", filled
> the date, then changed to "no" left a stale date that tripped
> `REVISIT_FIELDS_WITHOUT_REVISIT`, with the sentence explaining it pinned to a
> field the condition had just hidden. Every tool with skip logic gets the same
> correctness for free; it is cheap where it sits, since a write already pays for a
> database round-trip.
>
> (i) **A counter notifies as digits land; text still does not.** Text answers are
> written `silent: true` so a form cannot rebuild mid-word, which left anything
> *derived* from a number stale until something else happened to notify. My first
> fix was focus loss, described at the time as "the honest boundary". It was not: on
> Android, hiding the keyboard leaves the field focused, so `onFocusChange` never
> fires and filling all three vial boxes counted the first two. **The last figure a
> supervisor types is the one they most want counted, and it was the one that never
> registered.** The test was hiding it by calling `unfocus()` — a gesture a worker
> cannot make. A counter has no word to interrupt; prose keeps its silence.
>
> (j) **Two M-UI-005 violations of my own, caught at close, and the checklist line
> is now a test.** The vials balance coloured "balanced" in `statusSynced` teal, and
> the revisit advice used `statusPending` amber **because task 10.5 above says the
> word "amber"** — wording that predates the advisory palette Phase 7 had to
> introduce. Teal means *sent*; amber means *waiting to send*. Both now use
> `noticeSettled` / `noticeAction`. This rule has been broken in three separate
> phases and found by hand-reading every time, so `test/core/status_palette_test.dart`
> enforces it and names the file and line. It also **records two pre-existing
> violations rather than hiding them**: `section_hub_screen.dart` colours a finished
> section's "Complete" tick teal (Phase 3B, on the hub every `sectioned` tool uses)
> and `geo_point_field.dart` colours a good GPS fix teal (Phase 4). Left for a
> decision — both are shipped screens and restyling them is a design call, not a
> Phase 10 fix. The set may only ever shrink, and a stale entry fails the test.
>
> (k) **10.8 was closed against a live server, and the response is vendored
> verbatim** (`test/golden/campaign_rejection/rejected_tally.json`) — a deliberately
> violating tally pushed at a running instance, which is the only way to obtain that
> reply now that the device gate refuses such a record before it leaves. Every
> assumption the rejection path makes holds: the codes are ours, the paths index the
> **submitted array** (`households/0`) while the message names the household by its
> recorded `n` (23), and the messages are byte-identical in both directions.
> Recorded rather than authored on purpose — every other test here asserts a shape I
> chose, and a parser agreeing with its author is the failure mode that took MON-04
> four attempts in Phase 9.
>
> (l) **A resumed tally showed its DIP day as a raw UUID.** `optionsFor` labels the
> *picker* and `nameFor` labels a *stored answer* — two code paths for one string —
> and 10.1 taught only the first about `dip_day`. It fails **only on resume**, which
> is why nothing caught it: a first run never reaches `nameFor`. Both read one
> `_dayLabel` now.
>
> (m) **Verified on real hardware, an Infinix X6837** — not an emulator.
> `campaign_tally.sh` walks the gate opening from the device's own cached schedule,
> a day picked and its plan shown read-only, two households tallied with
> swipe-advance auto-numbering, the balance moving as digits land, and an
> inconsistent household refused with the contract's own sentence on its own card.
> It deliberately **submits nothing**: a tally is per DIP day, so one accepted record
> would make the next run's day unavailable. `campaign_hausa.sh` is the layout
> counterpart — zero overflows, with the totals bar the reason to write it (three
> labelled figures on one row, "Gidaje / Ƙasa da 5 / An yi allura" against the
> English 6/7/9 characters, and a ƙ that raises the line box). **Its overflow
> detector is proved before its silence is trusted**: the script injects Flutter's
> own wording via `adb shell log` and requires the count to find it, because a
> logcat that cannot be read produces exactly the same zero as a clean run.
>
> (n) **Every `ha` string in both campaign documents is published empty**, so a
> Hausa UI shows English section, field and stepper labels — only what the app owns
> is translated. Unchanged M-SYS-040 **data** gap, not a layout fault, and the same
> one open since Phase 6.

**DoD** (this phase had none, like Phase 7 before it): `bash
tool/durability/campaign_tally.sh` green on hardware — gate → day → read-only plan
→ two tallied households → live balance → a refusal on the offending card — plus
`campaign_hausa.sh` at the device's own font metrics with a proven overflow
detector, the ten-fixture conformance harness reproducing code, path, message and
order, and the live rejection shape pinned in both directions.

> **Server side is done** (backend phase 18, merged). What that fixes for us:
> both schemas are published (`rep07_tally`, `rep06_noncompliance` — already in
> `tools.dart`, documents already vendored), and the server **mirrors our
> cross-checks exactly** at ingest (sync contract §7.4). So the rules below are
> not "our validation" — they are one shared rule set with two implementations,
> pinned by `test/golden/campaign_crosschecks/` (vendored verbatim via
> `tool/sync_campaign_corpus.sh`; 10 fixtures, 7 machine codes).
>
> Three things the server owns, so we must NOT fight it:
> (a) **Identifiers are re-derived from the DIP day on approval** — state/LGA/
> ward/settlement/team come from the plan, not from us. We still send the
> device-only fields (vaccinator, recorder, first/last landmark) and they are
> merged on top.
> (b) **`revisit_summary` is recomputed server-side** from that day's approved
> REP-06 records. Ours is a live on-screen aid, never the truth of record.
> (c) **Envelope `project`/`community` may be omitted** for these two tools —
> the server derives them from `dip_day` (§7.5). Sending them is still fine.
>
> A tally is **per DIP day**: the next day is a new tally, never an edit.

| # | Task | Traces to |
|---|---|---|
| 10.1 | REP-07 tally: DIP-day select + identifiers prefill; **household cards with two 72 dp CounterSteppers** (U5 / immunized ≤ U5), swipe-advance auto-numbering, persistent running-totals bar. `counter_sequence` appearance graduates from its card-list fallback here | M-REP-001, FR-M-050 |
| 10.2 | End-of-day wizard: out-of-house counters, zero-dose, surveillance, vaccine accountability with **live vials arithmetic** (used+returned ≤ received) | M-REP-002 |
| 10.3 | **Cross-check engine** (pure Dart, no BLoC/DB): the 7 rules → `{code, path, message}` violations, ordered by payload position. Codes: `NO_HOUSEHOLDS`, `NEGATIVE_COUNT`, `IMMUNIZED_EXCEEDS_U5`, `VIALS_EXCEED_RECEIVED`, `UNKNOWN_VACCINE`, `REVISIT_FIELDS_WITHOUT_REVISIT`, `REVISIT_DATE_REQUIRED`. **Messages are contract, not copy** — "Immunized cannot exceed children under 5 in household 23" is quoted in FR-M-050 and asserted by the corpus; the household label is the recorded `n`, falling back to 1-based position | M-REP-002 |
| 10.4 | Violations block submit and surface on the offending card/field (not a bare dialog) | M-REP-002, FR-M-050 alt |
| 10.5 | REP-06 non-compliance rows; amber "revisit due" (same/next-day rule); revisited=Yes unlocks revisit fields (locked fields must be **cleared**, not just hidden — a stale value trips `REVISIT_FIELDS_WITHOUT_REVISIT`); a revisited row requires its date | M-REP-003, FR-M-051 |
| 10.6 | Context-gated tiles: REP-06/07 visible only when the cached `dip_schedule` holds an approved day for this user — no new endpoint, the inbox payload already carries it | M-REP-004 |
| 10.7 | **Cross-check conformance harness** (the 3.8 pattern): every fixture in `test/golden/campaign_crosschecks/` — valid ones produce zero violations, violating ones reproduce code + path + message + order exactly. Fails loudly on drift; re-vendor, never hand-edit | M-REP-002, P-QA parity |
| 10.8 | Rejection path: if a violating record ever *does* reach the server it comes back per-record `rejected` with `errors[].code/path/message` (§7.4) — surface it as needs-attention against the same field, and treat divergence between our verdict and the server's as a **bug to fix**, not a message to swallow | M-DATA-003, §7.4 |

## Phase 11 — Media pipeline & device care ✅

> **Deviations and decisions (2026-08-03).** 571 tests (from 531 at Phase 10),
> analyze clean, ARB 434/434, APKs 22.3 / 26.1 / 28.0 MB — **flat**, and **no new
> dependency**, which is the headline of a phase whose plan expected two.
>
> **This is the first phase where the biggest wins were things NOT built.** Two of
> its six tasks were cancelled on evidence, one was already built and merely
> unreachable, and a fourth turned out to be Phase 9's verification debt rather
> than code. What was left is genuinely new: the storage budget, the upload
> preference, the org profile mirror, and the last of the Settings stubs.
>
> **(a) 11.2a cancelled on a measurement — the phase's most useful hour.** The plan
> said build the backend's multipart counterpart. Measuring MinIO first showed
> every part but the last must be ≥5 MiB, so a ~200 KB sheet is a single part and
> multipart delivers **no resumability at all** at the sizes this app moves. Full
> reasoning in the 11.2 note below and D18. *The generalisable lesson: measure the
> floor before designing to the ceiling.*
>
> **(b) 11.4 dropped with a hand-over, not a deferral** (`docs/FUTURE_VOICE_NOTES.md`)
> — three cross-repo gates, none mobile's to open. `RECORD_AUDIO` came out of the
> manifest with it: a dangerous permission a worker can read, with no feature
> behind it.
>
> **(c) Two requirements named the wrong source, and both were checked rather than
> trusted.** M-MOB03-010 says the org profile comes from the reference stream; that
> stream's `organization` key is `ExternalOrganization` (partner orgs in a
> community), and the deploying org's own record is a singleton on no stream —
> D17, the D15 shape exactly. And M-SYS-031's "resumable chunks" wording was
> re-scoped in the SRD itself. **Both corrected at the source**, not just noted
> here, so the next reader is not sent where the last one went.
>
> **(d) The dependency surface did not grow, twice deliberately.** `battery_plus`
> was rejected for ~15 lines of Kotlin (three packages for one boolean, one of them
> a Linux DBus library under **MPL-2.0** — the only non-permissive licence that
> would have entered the tree, with 12.5's licence audit as a release gate), and
> `package_info_plus` was rejected for a constant pinned to `pubspec.yaml` by a
> test. The plan's `camera` package was never needed either: `image_picker` already
> sources the camera.
>
> **(e) The rules that had to hold, and now hold as tests rather than comments.**
> *"A FULL BUDGET NEVER BLOCKS A FORM"* (FR-M-030) and the upload preference gating
> media while the batch push goes regardless. Both are structural — a form answer
> never reaches `MediaVault` — but structural is not the same as pinned, and these
> are the two sentences in the phase that must not quietly become untrue.
>
> **(f) Everything unknown fails OPEN**, consistently: an unrecognised connection
> type, a platform that will not report charging, a logo that will not download.
> Refusing on unknown state would strand a worker's evidence, which is the worse
> mistake — the judgement Phase 8's role gate already made.
>
> **(g) Schema v6**, one new table holding a read cache. Snapshot dumped and a
> `v5 → v6` migration test added that also asserts a half-uploaded sheet keeps the
> `serverMediaId` that *is* its state machine.
>
> **Verified on real hardware (Infinix X6837, Android 13), not an emulator — and
> the phase was closed once BEFORE this was complete, which is the process failure
> worth recording.** 11.1 and 11.2b were walked on the handset as they were built,
> but 11.3's real behaviour, 11.5 and 11.6 were all written *after* the last
> install, and the phase was ticked anyway. The installed build still showed "About
> this app / Coming soon". That is verbatim the lesson this project already had
> written down — *a green on-device result is a claim about the code that was
> installed, not the code that ships* — and it was missed because the earlier green
> felt like coverage. **Re-install before closing, not before the last commit.**
>
> Re-run on the current build, everything now walked:
>
> * **11.1** — camera path end to end, device digest asserted equal to the
>   server's (`tool/durability/attendance_photo.sh`).
> * **11.2b** — the charging channel in **both** directions, the only way to know a
>   platform channel returns a real value rather than silently failing open. The
>   fingerprint switch also appears, so the availability check works on real
>   hardware.
> * **11.3** — a parked sheet read as `0.1 MB of 500 MB used · 1 photograph`, "Can
>   be freed now 0.1 MB"; **it was not auto-pruned**, which is the 80% gate working;
>   *Free up space* took it to `0.0 MB · Already freed 1` and the vault file was
>   gone while the row survived.
> * **11.5** — the logo **fetched from a live presigned url** (`pull_stream_applied
>   {"stream":"organization","logo":true}`) and rendered, with `2 of 18` at 11% from
>   the server. The vault then held exactly one 813-byte file — the logo, 785 bytes
>   plus nonce and MAC — while Storage reported `0.0 MB · No photographs`, which is
>   the "a downloaded logo is not upload backlog" decision confirmed end to end.
> * **11.6** — every Settings row real, About showing version and instance, and
>   Flutter's licence registry opening on the device (12.5's audit surface).
>
> **What these checks CANNOT reach, stated rather than implied:** the 80% banner and
> the full-budget refusal need 500 MB of real photographs, so on hardware they are
> unreachable by construction — that is exactly why `MediaBudget`'s ceiling is
> injectable and why those two live in `test/core/media_budget_test.dart` with a
> small real budget. The *gate* below 80% is verified live; the two states above it
> are not, and cannot be without a contrived build.
>
> **And the re-run found a defect only a clean provision could find** (fixed in the
> follow-up commit): `pullOrgProfile` was added to `PullService.pullAll()` and not
> to `InitialSyncService.steps`, so a freshly provisioned handset opened Settings →
> Your organization and read "Not received yet". **The Phase 6 shape exactly**, and
> the docstring on that very class warns about it. Resolved as a *decision* rather
> than a fifth step — no capture depends on the organisation's letterhead, the empty
> state already says it arrives on the next sync, and first run is the worst place to
> add a round trip that can fail — with a test asserting the absence so nobody
> "completes" the list.
>
> **Four harness defects fixed, three of them long-standing.** `ui_dump` handed
> back the *previous* dump when a window could not be read; `ui_screen` carried a
> **second copy** of the attribute parser that never got the single-quote fix, so a
> full Sync log printed as an empty screen for the third time in this project's
> life — and `fail()` prints `ui_screen`, so the bug hid the evidence exactly when
> it was needed. Both fixed by deleting the duplication: one parser, in one file,
> plus `find_node.py --rid` and `--list`.
>
> **Still open, and honestly so:** the two pre-existing M-UI-005 violations
> `test/core/status_palette_test.dart` records (`section_hub_screen`'s teal
> "Complete" tick from Phase 3B and `geo_point_field`'s teal good-fix from Phase 4)
> are a design call on shipped screens, not a Phase 11 fix. The set may only
> shrink, and a stale entry fails the test.

| # | Task | Traces to |
|---|---|---|
| 11.1 ✅ | Camera/photo service (add `camera`/`image_picker`); app-private encrypted files; sha256 addressing into `media_index` — **mostly delivered early in Phase 9; this task is the hardware verification Phase 9 could not do** | M-SYS-031 |
| ~~11.2a~~ | ~~Backend: a multipart/resumable upload counterpart~~ — **NOT BUILT 2026-08-03, and the reason is measured, not assumed.** S3-compatible multipart cannot express resumability below 5 MiB, and this app's media is ~200 KB. D18 | M-SYS-031 |
| 11.2b ✅ | Mobile: **Wi-Fi + charging preference** — the half of 11.2 that survives. Chunking is out; the bounded retry with a fresh signed URL per attempt already ships | M-SYS-031 |
| 11.3 ✅ | 500 MB budget: 80% banner, auto-prune confirmed uploads, 100% blocks **only new media** (never forms); Settings → Storage breakdown + one-tap prune | M-DATA-005, FR-M-030 |
| ~~11.4~~ | ~~Voice-note affordance on long-text fields [S]~~ — **DROPPED 2026-08-03**, hand-over written: `docs/FUTURE_VOICE_NOTES.md` | M-SYS-041 |
| 11.5 ✅ | Org Profile read view (logo, compliance bar, sections) — **not from the reference stream; that premise is wrong.** `GET /api/v1/organization/profile` + a local mirror | M-MOB03-010 |
| 11.6 ✅ | Settings completion: app lock config, sync detail, about/licences screen | — |

**DoD** (this phase had none either, like 7 and 10):
`bash tool/durability/attendance_photo.sh` green on a real handset — intent →
OEM camera → app-private encrypted vault → four-step drain → parked, with the
**device digest asserted equal to the server's `sha256`**, plus the cancel path
leaving no phantom row; the charging channel demonstrated in **both** directions via
`dumpsys battery set status 3` (deferral logged) and restored (no deferral); the
storage budget's *"a full budget never blocks a form"* test passing; a `v5 → v6`
migration test; and `/settings/storage`, `/settings/about` and
`/settings/organization` in the Hausa layout walk with the org mirror seeded.

> **11.1 is not what this row used to say, and the difference is worth stating.**
> Phase 9 built the whole media slice early to serve MON-04's paper path —
> `image_picker` (the first new dependency since Phase 2), `MediaVault` (AES-GCM,
> app-private, addressed by the sha256 of the *plaintext*), the `media_index` row
> and the four-step uploader. So the code 11.1 asks for exists. What did **not**
> exist was any evidence it worked: Phase 9 recorded "no emulator can exercise
> MON-04's paper path honestly" and left it open. **The `camera` package is not
> needed** — `image_picker` already sources the camera through an intent, and a
> second plugin would add native code to do what one already does.
>
> **11.2 was split because the server had no chunked-upload counterpart at all**
> (zero occurrences of chunk/multipart/resumable), and Salim's first call was to
> build the server side rather than ship a mobile shape nothing can accept — which
> would have been a fourth instance of the D4/D7/D11 class.
>
> **Then the storage layer was measured, and 11.2a was cancelled on the strength of
> it (2026-08-03).** MinIO enforces S3's rule that every multipart part but the last
> must be ≥5 MiB: 4 MiB + a tail is rejected `EntityTooSmall`, 5 MiB + a tail is
> accepted, and a *sole* part of any size is accepted because it is the last one.
> A photographed sheet measured **184–231 KB on a handset in 11.1**, so multipart
> yields exactly one part — byte-for-byte the PUT already shipped, plus three extra
> round trips, with **no resumability whatsoever**. Real sub-5 MiB resumability
> would mean per-chunk objects plus server-side assembly (a model, ~4 endpoints, a
> worker task and temp-object GC, and matching device state) to avoid re-sending
> ~130 KB when a link drops. Not worth it against a 200 KB payload that takes ~80 s
> even at 20 kbps, well inside the 15-minute URL, on an uploader that already
> retries with a fresh URL and a bounded attempt count. **Revisit on pilot data.**
>
> Corrected at the source rather than left to mislead: the backend's
> `sync-contract-v1.md` §7.7 carries the measurement table, **M-SYS-031's own SRD
> wording was re-scoped** away from "resumable chunks", and the mobile comments that
> promised them now say what was decided. Full write-up: D18 in
> `docs/BACKEND_SCORING_FIXES.md`. **The generalisable lesson: the requirement was
> written against a mental model of HTTP uploads rather than the storage product
> underneath, and the two only disagree below 5 MiB — the entire range this app
> works in. Measure the floor before designing to the ceiling.**
>
> **11.3's decisions (2026-08-03).** (a) **"Pruned" is not a stored state** — a
> pruned row is a row whose *file* is gone, nothing else. No schema change (the
> media table stays at v5), no flag that can disagree with the filesystem, and no
> way for a crash between "delete the file" and "record that I did" to leave a lie
> behind. (b) **Usage is measured from the files, not from `row.bytes`**: the
> ciphertext carries a nonce and a MAC, and what fills a handset is the file — a
> budget quoting the plaintext would let the device creep over its own limit.
> (c) **Only `parked` rows are pruned.** `uploaded` and `confirmed` are *not* safe:
> the uploader reads the file at step 2 and a row is not done until
> `parkedRecordId` is stamped, so pruning one mid-flight turns a slow upload into a
> lost one. `needsAttention` is kept too, because somebody may yet fix and resend
> it and deleting the only copy is the one irreversible act here. (d) **Auto-prune
> is gated on the 80% mark** rather than run every time, so a handset with room
> keeps its copies — and it sits immediately after the drain in a sync run, off
> every capture path (Phase 5's rule). (e) **A duplicate is never budget-refused**:
> identical bytes overwrite the same content-addressed file and cost nothing, which
> is also why the check cannot live on the screen — only the digest knows whether
> the file is new. (f) **The budget size is injectable, purely so a test can fill
> it**: the accounting reads real files, so a synthetic row claiming 500 MB proves
> nothing, and shrinking the ceiling keeps the code under test identical to the code
> that ships.
>
> **11.2b's decisions (2026-08-03).** (a) **Both switches default to OFF**, against
> the obvious choice: "Wi-Fi only" looks considerate until you picture a worker
> whose settlement has no Wi-Fi, whose every sheet then sits on the phone
> indefinitely with nothing on the device explaining why. A sheet is ~200 KB — a
> few naira — so the cost of sending is small and the cost of never sending is
> somebody's payment record. (b) **Every unknown fails OPEN**: an unrecognised
> `ConnectivityResult`, a VPN, a platform that will not answer — all proceed. Same
> judgement as Phase 8's role gate. (c) **`battery_plus` was rejected for a 15-line
> platform channel**: it pulls three packages for one boolean and one of them
> (`upower`) is a **Linux DBus library under MPL-2.0** — dead weight on a handset
> and the only non-permissive licence that would be in the tree, with 12.5's
> licence audit as a release gate. The channel is bounded by a 2 s timeout, because
> Phase 5 lost a whole process to an unbounded platform-channel await in the sync
> path. (d) **Auto-prune runs even when the drain is gated** — a device deferring
> uploads is precisely a device accumulating files, so freeing the delivered ones
> must not be gated too.
>
> **Verified on hardware, in both directions**, which is the only way to prove a
> platform channel returns a real value rather than silently failing open: with
> `dumpsys battery set status 3` the log records
> `media_upload_deferred {"gate":"waitingForCharger"}`; with charging restored the
> same run defers nothing. A null-returning channel would have logged nothing in
> either case and the preference would have been a no-op nobody noticed.
>
> **A harness bug found by that verification, and it had fooled this project
> twice before.** `ui_screen` carried its **own copy** of the dump attribute parser
> and never received the single-quote fix `find_node.py`'s `_raw_attr` documents:
> `uiautomator` switches an attribute's delimiter to `'` when the value contains a
> `"`, so every diagnostics entry — detail is JSON — was invisible, and a full Sync
> log printed as an empty screen. `fail()` prints `ui_screen`, so the bug hid the
> evidence at the one moment it was needed. The duplicate parser is deleted;
> `ui_screen` now calls `find_node.py --list`.
>
> **11.6's decisions (2026-08-03).** (a) **"Sync detail" was already built and
> nobody could find it.** `SyncDetailsSheet` has shown what is waiting, what needs
> fixing and per-stream freshness since Phase 5 — reachable only by tapping the
> sync badge on Home. The Settings tile opens **that sheet**, so its private opener
> became `openSyncDetails`; a second screen would have been two things to keep in
> step for one question. Checking before building saved the whole item. (b) **The
> biometric toggle was genuinely missing**: fingerprint unlock was offered only
> *during* PIN setup, so a worker who skipped it, or whose print was enrolled
> later, could never turn it on. It renders only when the hardware has an enrolled
> print, and **turning it ON proves the finger first** — otherwise anybody holding
> an unlocked phone could add a way in that is not the owner's. Turning it off needs
> no proof. (c) **App version without a dependency**: Flutter cannot read the
> pubspec version at runtime without `package_info_plus`, and 11.2b had just
> declined three packages for one boolean, so `BuildConfig.appVersion` is a
> constant **pinned to `pubspec.yaml` by a test**. (d) **Licences are
> `showLicensePage`** — `LicenseRegistry` already collects every package's text at
> build time, so it is both complete and free, and it is the surface 12.5's licence
> audit reads. (e) `PinSetupScreen` said "Create your PIN" when reached to *change*
> one; it now says "Change your PIN", because telling somebody to create a PIN they
> already have reads as though the app has forgotten them.
>
> **`_StubTile` is deleted — there are no stubbed rows left in Settings.** What is
> deliberately *not* offered is the auto-lock interval: it is a
> `--dart-define` (`APP_LOCK_IDLE_SECONDS`) that the durability harness stretches,
> not a user preference, and a switch for it would imply a control that does not
> exist.
>
> The rule that mattered most is a **test**, not a comment: *"A FULL BUDGET NEVER
> BLOCKS A FORM"*. It is structural — a form answer never reaches `MediaVault` — but
> FR-M-030's "new media blocked, forms never" is the one sentence here that must not
> quietly become untrue. Eight mutations are caught across the unit and widget
> tests, including the prune button doing nothing and the screen not reloading after
> it. `/settings/storage` joined the Hausa layout walk, because the usage card puts a
> figure, a unit and a total on one line.

## Phase 12 — Hardening & release ✅ (12.3 open by design — see below)

| # | Task | Traces to |
|---|---|---|
| 12.1 ✅ | P-QA-1 soak: ~~CI device farm~~ → the fleet's own handset + CI made real. **Green on hardware: 0 lost, 0 duplicated** | M-NFR-001 |
| 12.2 ✅ | Performance: cold start ≤ 3 s, 60 fps at 1k communities on 2 GB reference device; **APK: review the per-ABI size against the 40 MB target and justify whatever it is** — the number is a release decision, not a build failure (see the invariants note) | M-NFR-002/006 |
| 12.3 ⬜ | **Native Hausa review** of all strings + option labels (release gate) — **open by design, see below** | M-SYS-040 |
| 12.4 ✅ | Accessibility audit: TalkBack labels, touch-target sweep, contrast | M-SYS-041 |
| 12.5 ✅ | Security pass: no PII in logs, cert-pinning option (per-instance config), licence audit in CI | M-NFR-005, SAD §2 |
| 12.6 ✅ | Shorebird code-push decision (~~off by default~~ → declined) + in-app upgrade prompt (already existed) | — |
| 12.7 ✅ | Pilot checklist: ≥ 90% unaided task success protocol (P-QA-4), device provisioning guide | M-NFR-003 |

### The finding that matters more than the rest of the phase

**The release build did not start.** Measuring cold start meant installing a
`--release` APK, which this project had never done on a handset, and it died in
`handleBindApplication` before a line of Dart ran:

```
java.lang.RuntimeException: Unable to get provider androidx.startup.InitializationProvider:
  java.lang.NoSuchMethodException: androidx.work.impl.WorkDatabase_Impl.<init> []
```

WorkManager registers through `androidx.startup` and stores its state in Room;
Room constructs the generated `_Impl` reflectively by name; R8 removes a
constructor nobody calls. Reproduced on the physical Infinix **and** an API-30
emulator, so it is R8's doing, not an OEM's. Fixed with
`android/app/proguard-rules.pro` — minimal, specific keeps, because a blanket
keep would take the shrinking with it and a 25 MB download is something a field
worker pays for.

**Why eleven phases of green on-device results could not have seen it:** every
scenario in `tool/durability/` installed a **debug** APK, and R8 does not run in
debug. Every durability run, Hausa walk, sync round trip and media check was a
claim about an artifact nobody installs. `install_app` now builds `--release` by
default (Salim's call), with `DEBUG_APK=1` for diagnosis.

**Generalise, and this is the phase's lesson:** the project already knew that *a
green on-device result is a claim about the code that was installed* (Phase 7) and
that *re-install before closing, not before the last commit* (Phase 11). Both
were about **which revision**. This is the same mistake one level up — the right
revision, the wrong *build mode* — and no amount of re-installing would have
caught it, because the harness was reinstalling the wrong thing faithfully every
time.

### Deviations and decisions

**12.1 — there is no CI device farm, and the 3-day simulation already existed.**
Re-scoped at Salim's direction: `tool/durability/soak.sh` runs it on the fleet's
own handset, and the repo's CI was made real (it had never executed — `origin`
existed but sat 36 commits behind). The 3-day requirement is **split on purpose**:
`test/live/sync_roundtrip_live_test.dart` already owned *time* (the 30-minute
backoff ceiling against a dead host, "three days offline, two kills"); the soak
owns *the device*. `am force-stop` is **not** a battery death — it delivers
lifecycle callbacks and lets the process flush — so the soak uses `kill -9` on the
pid, landing mid-run so captures exist on both sides of it, plus a real reboot.
The verdict is a `GROUP BY` in Postgres, because a duplicate shows as one row on
the Communities list either way and a loss looks exactly like a capture never
made.

**12.1 — the soak now runs end to end but has NOT reached a green verdict, and
chasing it found five real things.** Updated 2026-08-04 after four runs on the
Infinix. The capture flow works now: 4 of 4 captures made offline, the queue
survived the kill, the reboot completed. What was fixed on the way:

1. **`soak.sh` needed `DEV_EMAIL`/`DEV_PASSWORD`** (`discover_geo` signs in), or
   `set -u` killed the run with only `DEV_EMAIL: unbound variable`.
2. **MOB-04 requires a Settlement *picker*, not just the settlement-name box** —
   and nothing answered it, so `Done` refused and the screen looked complete. The
   dev instance turned out to hold **zero settlements** ("Nothing matches your
   search"); seeded now. `discover_geo` prefers a ward that *has* one and warns
   when none does — the same lesson that function exists for, one level deeper: a
   chain with a ward is not necessarily a chain with a settlement.
3. **The IME was eating taps.** `disable_soft_keyboard` cannot remove the
   keyboard on this handset, so a tap low on the screen hit a key instead —
   which is where `Stable` → `Stablev` → `Stablevv` came from, silently
   corrupting the field being asserted on. `ui_hide_keyboard` before the low taps.
4. **`kill -9` is refused on a release build** (the shell may only signal a
   debuggable app), so "the process outlived a SIGKILL" meant the kill never
   landed. Now tries SIGKILL → HOME+`am kill` → `force-stop` and **logs which one
   it got**, because a soak that quietly downgrades to a cooperative stop asserts
   far less than its name.
5. **The verdict queried the wrong model** (`projects.Community`, not
   `mobilization.Community`) — a failure that only shows after the whole run.

**RESOLVED 2026-08-05 — P-QA-1 IS SATISFIED, and the "lost captures" were my
own query.** Read from `workflow.Submission`, **every capture of every soak run
is on the server exactly once**: `soak0804220439 r1–r4`, `soak0804223011 r1–r4`,
`soak0805010713 r1–r4`, all ×1, across SIGKILLs and a reboot. **0 lost, 0
duplicated (M-NFR-001).** The device's own log agrees —
`push_batch_applied {accepted:5, duplicate:0, rejected:0, requeued:0}`.

The runs previously written up here as LOST were **not** lost. The verdict query
counted `projects.Community`, which is *materialized later on approval*, so it
was asking "has a supervisor approved these yet" and reading "no" as total data
loss. Fixed to count submissions, with the reason in the script.

**The session expiry was real, and the sign-in it asked for did not exist.** With
four captures queued the badge read *"Sign in again to send"*, a push ran and
sent nothing ("0 sent · 0 received"), and the outbox stayed full. That is correct
behaviour — capture is never blocked by auth (AC-M-SYS-004-A) but *sending* needs
a live session — and the scenario now stops with a message saying the captures
are queued and **not** lost, rather than reporting them as lost. Driving the
re-sign-in is the remaining work.

**That is the most pilot-relevant thing this phase turned up.** A mobilizer who
works three days offline returns to a handset that must be signed into again
before a single record leaves it, and the only thing that says so is five words
on a chip. Neither usage guide mentions it; `docs/PILOT_CHECKLIST.md` now carries
it as task 11 with a note on why task 10 does not cover it.

The earlier diagnosis below still stands as the record of how it was isolated:

**12.1 — the first failure, and the blocker was older than this phase.**
`tool/durability/soak.sh` is written and runs on the Infinix as far as the first
capture: instance discovery, release install, airplane mode, launch, unlock, and
into MOB-04's community profile. It then fails with `'Send' never appeared` — the
section's **`Done` stays inert** and the run stops.

Running it found one real bug of its own (`discover_geo` needs `DEV_EMAIL` /
`DEV_PASSWORD`, which the script never set, so `set -u` killed it with nothing but
`DEV_EMAIL: unbound variable`) — fixed. What it did **not** find is a fault in the
soak, and two experiments say so:

* **`run.sh` fails identically** — same screen, same inert `Done` — and that
  scenario predates this phase and used to pass. So it is not the new script.
* **A debug build fails identically too** (`DEBUG_APK=1`). So it is **not** the
  switch to release builds either; the release change is exonerated.

The cause is therefore environmental to this handset or this instance, and it is
**not yet established**. One hypothesis was checked and disproved: the dump shows
only `Easy access / Accessible / Riverine`, which looked like the seed having lost
"Hard to reach" — but the backend has `accessibility_status | hard_to_reach |
Hard to reach | active=True`, and it is simply above the fold after
`ui_scroll_bottom`. The remaining lead is a **tap landing during a glide**, which
this harness already documents ("a scroll started by `ui_reveal` is still gliding
when the dump is taken, so taps land where the row *was* — settle ~1.5 s after any
reveal"), leaving a required field unanswered so `Done` is correctly inert. The
stray character in `EditText Stablev` — the script types `Stable` — is evidence of
input landing imprecisely on this device. Chase that first.

**Do not read 12.1 as done.** The CI half is (the repo pushes and the workflow can
run); the soak half is a script that has never reached its own assertion, and
M-NFR-001's "0 lost, 0 duplicated" is therefore still unproven on hardware.

**12.2 — the 2 GB reference device is an emulator, and its raster figure is not
about this app.** Measured three ways: Infinix X6837 (7.8 GB) build p90 2.9 ms /
raster p90 3.4 ms / **0 of 250 frames** over budget; `commr_api30_lowram` (2.0 GB)
build p90 2.2–3.0 ms but raster p50 29.5 ms; `commr_api35` (2.5 GB) raster p90
20.5 ms. The two AVDs sit **2× apart on raster with 0.5 GB between them** while
the handset doing identical Dart work is 12× faster than either — an emulator
rasters through a host-GL translation pipe, so that number describes the
developer's Mac. Hence `--dart-define=PERF_EMULATED_GPU=true`, which downgrades
the raster assertion to a report; strict is the default so an emulator run must
declare itself. **Not verified, and one cheap handset closes it:** M-NFR-002 names
a 2 GB device and this project has no physical 2 GB phone, so the raster half is
confirmed at 7.8 GB and inferred at 2 GB.

**12.2 — `cold_start_ms` was returning an empty string on the fleet's own
handset, silently.** It parsed `TotalTime` from `am start -W`; Transsion ships
`TranActivityTaskManager`, which prints no `TotalTime` and emits no
`Displayed …: +1s234ms` either. `run.sh` logs the value inside a sentence, so
every run on this device printed `cold start:  ms` and read as though a number
were there. Now timed **on the device** around a poll of `mCurrentFocus`, so no
adb round trip lands inside the measurement, and it returns 1 rather than
printing an empty measurement. Release cold start: **367–607 ms** against 3000 ms,
with a thousand communities already in the store.

**12.4 — the audit's first finding was on the home screen, and it was ours.** The
project chip and the sync chip were a hand-typed `height: 40`, under M-SYS-041's
48 dp floor *and* under this app's own `AppSpacing.touchMin` (56), the token whose
doc comment names "chips with actions" as its case. A number typed in place of a
token is invisible to review and to the design system alike. Everything else
passed — 18 screens, three guidelines — and **all three guidelines were proved
able to fail before the green was believed**. Worth keeping: stripping
`Semantics.label` off the project chip changed nothing, because the `Text` inside
still supplies one to the merged node. The guideline asks whether a node has *a*
label, not whether it has the right one, so a wrong label is a human finding.

**12.4 — M-UI-005's known-violation set is empty.** `section_hub_screen`'s teal
"Complete" tick and `geo_point_field`'s teal good-fix, both pre-existing since
Phase 3B/4, swept to `noticeSettled` at Salim's direction. The set is kept rather
than deleted with its last entry, because it is what makes an exemption cost
something.

**12.5 — Android's cleartext protection does not apply to this app.** `targetSdk`
36 denies cleartext by default and it makes no difference: `dart:io` sockets do
not consult `NetworkSecurityPolicy`. A handset pointed at `http://` syncs
household data in plaintext and the platform stays silent. The setup screen now
says so in plain language — advisory and non-blocking, because `http` is
deliberately still accepted for local development, and read through
`ServerConfig.normalize` so a bare domain (which becomes `https`) is not flagged.

**12.5 — the licence audit corrected the record on its first run.** MPL-2.0 was
already in the tree via `connectivity_plus → nm → dbus`, having been given as the
reason to decline `battery_plus` in 11.2b ("the only non-permissive licence that
would be in the tree"). That decision stands on its own merits; its stated reason
did not. Both exempted **with a measurement, not an argument** — the generated
`dart_plugin_registrant.dart` reaches the Linux plugin through a *runtime*
`if (Platform.isLinux)`, so "tree-shaking drops it" is a claim about the AOT
compiler: `org.freedesktop.NetworkManager` is absent from the arm64 release
snapshot while `sync_run_started` is present as a control proving the search works
on that binary.

**12.5 — backups were on.** `android:allowBackup` defaults to *true*, so the
encrypted store, the media vault and preferences were all eligible for Android
cloud backup and `adb backup`. Off now, and pinned by a test, because its
*absence* is the dangerous state.

**12.6 — Shorebird declined rather than defaulted off.** A paid hosted service the
app would phone home to, against both the outright ban on SDKs that phone home
and the per-organization self-hosting model. The in-app upgrade prompt the task
asks for **already existed** and is better than a version check: a form whose
document outruns the build renders *"This form needs a newer app — ask your
supervisor to update"*, driven by what the server publishes rather than by a
number anyone has to maintain. The backend has no `min_app_version` endpoint and
now needs none.

**12.3 — open by design, and it stays a release blocker.** No first-language
speaker has read any Hausa string. The packet is refreshed (718 rows: 435 app
strings with 31 flagged; 283 option labels and 302 document strings with none),
and the gate has two halves needing two different people — a reviewer for the app
strings, and backend *data* for the other 585, which reaches handsets over
`/sync/reference` and `/sync/schemas` with no app release. Blocking the phase
would stop seven tasks on a person's calendar; blocking a Hausa-first pilot is
correct. See `docs/l10n/README.md` and `docs/PILOT_CHECKLIST.md`.

**Phase 12's character:** where Phase 11's wins were things *not built*, this
phase's were things *not previously looked at*. Four of the seven tasks found a
real defect in something already believed to be working — the release build, the
cold-start helper, the home screen's touch targets, the licence tree — and three
of those four were invisible precisely because a check existed and was measuring
the wrong thing.

**DoD:** `flutter analyze --fatal-infos` clean; **589 tests** green (571 at Phase
11); ARB parity 435/435; `python3 tool/licence_audit.py` clean; a **release** APK
builds, installs and launches on the Infinix X6837; cold start 367–607 ms against
the 3 s budget; 1 000 communities scroll with 0 of 250 frames over 16.67 ms on
hardware; `test/widgets/accessibility_test.dart` green across 18 screens;
`android:allowBackup="false"` pinned by test; CI runs analyze + test + ARB parity
+ licence audit + per-ABI APK size on a repository that now actually pushes.

**Two things the DoD deliberately does NOT claim**, because they are not true yet:
the **soak has never reached its own assertion** (12.1 above), so M-NFR-001's
"0 lost, 0 duplicated" is unproven on hardware; and **no CI run has been observed
to pass** — `main` is pushed and the workflow can fire, but the repository is
private and `gh` is not installed on this Mac, so "CI is green" is not a claim
anyone has checked. Both are one session's work and neither is a code change.

---

## Phase 14 — MON-01 becomes the Implementation Plan ✅

Goal: the MON-01 tool reads as the thing it tracks, takes its statuses from reference
data, opens from a community, and can show a row's history.

> Done 2026-08-28. Deviations/notes:
>
> **(a) The tool already did what was asked, and that was the finding.** The brief was
> "build the implementation plan tool on mobile, under the monitoring tools, so field
> workers can update a community's action plan like the web". All of that shipped in
> Phase 9.1 and MON-01 has been in the Monitoring section of the grid since —
> `ToolCategory` is derived from the `'MON'` code prefix and `home_filter_test` already
> proved the tile appears there and nowhere else. What follows is the gaps that turned
> up while checking, not a build.
>
> **(b) The status vocabulary was hardcoded, which is the bug phase 13.2 removed
> everywhere else.** `kTrackerStatuses = ['planned','ongoing','completed']` in the
> tracker domain. `plan_activity_status` is an *editable* list, so an admin's addition
> reached the web plan grid, the web tracker grid and the MOB-08 form and stopped here;
> a row already holding such a code read as "Not set" in the list and sat unselected in
> the sheet, so the only way to save a comment was to overwrite a status nobody chose.
> The sheet's `_statusLabel` also fell back to **"Completed"** for anything unknown —
> unreachable as written, and a trap one edit away from being reached.
>
> `OptionCatalog` gained `choicesOfList(listCode, …)` beside `choicesFor`, sharing the
> existing `_choiceOutsideList` so the "readable but not offerable" rule stays in one
> place. The row's own code is passed as `answered`, which is what keeps a retired
> status visible **and selected**.
>
> **(c) `BigSegmented`'s 2-3 assert was not relaxed, and should never be.** It is the
> guard between a growing option list and a clipped control at 360 dp in Hausa. The
> sheet mirrors the renderer's own rule instead: 0 options → a line of copy with
> `_status` untouched, 1 → a tile, 2-3 → segments, 4+ → tiles. The three status icons
> moved into `pictogram_registry`, so a fourth code arrives with no icon rather than
> borrowing a wrong one.
>
> **(d) Hausa had to be fixed in refdata, not bridged in Dart.** The three status
> labels had real reviewed Hausa in ARB and `plan_activity_status` had none, so reading
> labels from the mirror would have traded a live bug for a Hausa regression on the
> screen field workers use most. A Dart fallback map was rejected — it re-creates the
> duplication W-SYS-013 deleted and makes the handset disagree with the web on a subset
> of codes. The translations moved into the backend fixture, the seed was re-vendored
> (`_meta.version` → `1.6-status-labels-in-hausa`; without the bump `ensureSeeded()`
> no-ops), and the admin UI gained the Hausa label field it never had.
>
> **(e) A live bug the tests could not see.** `TrackerRowRepository._communityNames()`
> keyed on `communities.id`, but that column is `mine?.id ?? serverId` while a tracker
> row's `communityId` always comes from the inbox and is always the *server* id. So for
> every community this device mapped itself, the card rendered with **no community
> name** and sorted under the empty string. `PullService._projectForCommunity` already
> used the both-ids predicate for the same reason. Found by planning the community
> filter; now covered by a test.
>
> **(f) The Hausa walk earned its keep again.** The new filter bar — a settlement chip,
> the Mine chip and the hint on one `Row` — overflowed at 360 dp in Hausa and the walk
> caught it before the change left the machine. Three growable things on one line is
> one more than a narrow screen has room for; it is a `Wrap` with the hint below now.
> The walk also gained `/tool/mon-01?community=…` and a four-option status list, since
> it previously visited the tool and never opened its sheet.
>
> **(g) Row history is the app's first live read, and stays off the save path.** No
> drift column, no inbox slot: `TrackerRowChange` is append-only and never pruned, so a
> history stream can never quiesce on a shared cursor whose merge pins to the truncated
> stream and replays the others; and it would mirror a fleet-wide record of other
> people's names permanently onto a handset. Keeping it out of drift keeps
> `schemaVersion` at 7 — no migration, no exported schema, no generated migration test.
> The cost is in the copy, and the empty state says *when* the history will appear
> rather than that the worker is offline (M-UI-006). The test that matters asserts Save
> still queues its delta with the server unreachable.
>
> **(h) `trackerTitle` and `toolTracker` held the same string**, so the rename collapsed
> them and the AppBar now reads the tile's key — tile and screen cannot drift. Worth
> knowing: the CI parity gate is one-directional (`en ⊆ ha`), so a key deleted from
> English and left in Hausa passes green as dead weight. Both files were checked.
>
> **(i) The file and the folder keep their names.** `my_activities_screen.dart` and
> `lib/features/tracker/` — it is the same screen, and renaming either costs every
> reader who greps the Phase 9 notes for it.

| # | Task | Traces to |
|---|---|---|
| 14.1 ✅ | Renamed to **Implementation Plan** / **Shirin Aiwatarwa**; `trackerTitle` collapsed into `toolTracker` | M-MON01-010 |
| 14.2 ✅ | Statuses from the option mirror via `OptionCatalog.choicesOfList`; segmented→tiles above 3; glyphs in the registry | W-SYS-013, M-MON01-020 |
| 14.3 ✅ | Openable from a community (`?community=`), both-ids resolution, activity count on the detail screen, clearable scope chip | M-MON01-010 |
| 14.4 ✅ | Row history read live (`TrackerHistoryRepository`), never mirrored | FR-M-040, sync contract §7.10 |

**DoD:** an option an admin adds reaches the sheet after a sync, in the admin's order,
with its Hausa label; a row holding a retired code still reads as that code and saving a
comment does not clear it; a community's detail screen opens its own activities and says
how many, for a community this device mapped itself as well as one it pulled; and with no
reachable server the history sheet explains when it will appear while Save still queues
its delta. Backend half: `docs/plan/phase-31-tracker-row-vocabulary.md` in the platform
repo.

---

## Phase 15 — The forms ship with the app ✅

Goal: a tool renders on a device that has never synced, and a device that genuinely
cannot render one says why truthfully.

> Done 2026-08-30. Deviations/notes:
>
> **(a) The bug was a sentence, not a missing feature.** A tool with a `schemaCode` and
> no row in `formSchemas` fell through to `PlaceholderToolScreen`, which says *"This tool
> arrives in build phase 13."* MOB-08 is built, published, and titled "Action Plan" on the
> server — the device had simply not pulled the document. A screen that explains an
> absence with the wrong reason is worse than one that says nothing, and this one sent the
> reader to the roadmap for something a sync fixes.
>
> **(b) The documents ship in the bundle now.** `tool/build_form_schema_seed.py`
> generates `assets/seed/form_schemas_seed.json` from the backend's own corpus — 14
> documents, 126 KB, highest version per code — and `SeedLoader` applies it beside the
> option lists on first launch. Version-gated on a **content hash** rather than a
> hand-picked string, because a version somebody forgets to bump is a seed that never
> lands (the 13.2b lesson, now structurally impossible).
>
> **(c) `insertOrIgnore`, never upsert.** The backend reconciles a published document in
> place when a change only widens it — phase 30 removed the bound `enum`s that way — so a
> *synced* v1 can be newer than the bundled v1, and an upsert would push the stale asset
> back over it. A document the device already has, from any source, wins. Only the highest
> version of each code is seeded: a device that has never synced holds no drafts against
> an older version, so there is nothing for one to bind to.
>
> **(d) The two seeds are isolated.** `main` awaits `ensureSeeded()` before the app can
> open, so one unreadable asset must not take the launch down or deny the device the
> other seed. A failure goes to the diagnostics log rather than being swallowed — a device
> that renders no forms should be able to say why.
>
> **(e) The placeholder now tells the two states apart.** No `schemaCode` → "arrives in
> build phase N", which is what it always meant. A `schemaCode` with no document →
> "arrives with the next sync", the when and not the why (M-UI-006). Still reachable after
> the seed, for a tool published after a build shipped.
>
> **(f) A test that deadlocked rather than failed.** Seeding inside a `testWidgets` body
> hung for ten minutes and reported nothing: `rootBundle` goes through a platform channel
> and a widget test's fake-async zone never drains it. `tester.runAsync` is the remedy.
> Worth knowing before the next person loads an asset in a widget test — the plain
> `test()` in `form_schema_seed_test.dart` never hit it.

| # | Task | Traces to |
|---|---|---|
| 15.1 ✅ | `tool/build_form_schema_seed.py` + `assets/seed/form_schemas_seed.json` | M-SYS-011 |
| 15.2 ✅ | `SeedLoader.ensureSchemasSeeded`, gap-filling and isolated from the option seed | M-SYS-011 |
| 15.3 ✅ | Placeholder tells "not built" from "not synced" | M-UI-006 |

**DoD:** the Action Plan opens and renders on a device with nothing synced and no schema
row inserted by hand; a document already on the device survives seeding untouched; every
tool in `kTools` with a `schemaCode` has a document in the seed, enforced in CI; and a
tool with no document says a sync will bring it rather than naming a build phase.
Backend half: `docs/plan/phase-32-rollups-and-by-id-scope.md` in the platform repo.

---

## Phase 16 — Choose the community, and make Refresh mean it ✅

Goal: the Implementation Plan lists one community's activities at a time, and "Get
forms and lists again" can actually refresh the mirrors a worker presses it for.

> Done 2026-08-30. Deviations/notes:
>
> **(a) The community comes first, and nothing is listed until one is chosen.** The
> tool listed every activity in scope, which on a device covering several communities
> is another community's work in front of somebody who came to update one row of
> their own. "All activities" is a choice a worker can make — it is still in the
> picker — but it is not what happens when they have not chosen. A `PickerRow` at the
> top chooses one, counted (`Dawakin Kudu (3 activities)`) so the choice can be made
> before the tap. `PickerRow` rather than a `DropdownButton`: it is this app's control
> for "a long list you choose one thing from", it searches, and it opens full-width
> instead of into a menu that clips a settlement name at 360 dp.
>
> The remembered value therefore distinguishes **three** states, not two: missing is
> never-chosen (the prompt), `''` is chose-all, an id is that community. The empty
> state before a choice is a *prompt* and must not say there are no activities —
> nothing has been looked at yet.
>
> **(b) The options come from the rows, not from the communities mirror.** A picker
> that offers a community with nothing in it is a tap that lands on an empty screen,
> and nothing distinguishes that from a filter the worker got wrong. A row whose
> community is not in the mirror still gets an entry named by its id — that state is
> ordinary (the background isolate pulls the inbox without communities on every run),
> and dropping those rows from the selector would hide work the list is showing.
>
> **(c) The choice is remembered, but only while it still holds activities.** A
> worker on one community all week should not re-choose it daily; a remembered
> community whose rows have gone would open the tool onto an empty screen nobody
> asked for, so it asks again rather than falling back to everything — falling back
> to "all" would answer with another community's work, which is the thing this phase
> is removing. A community in the route still wins: arriving from a community's own
> screen is a statement about this visit.
>
> **(d) "Get forms and lists again" could not refresh this list, and the reason it
> could not was wrong.** `refreshableStreams` excluded `inbox` on the grounds that
> re-reading it from a null cursor "invites the server to re-send a wipe this device
> already carried out". `wipe` is `bool(device.wipe_requested)` — a live flag on the
> Device row, sent on *every* inbox pull whatever the cursor says, and never cleared
> server-side. The cursor was never what protected a wiped handset. The exclusion
> bought nothing and cost the only way to ask for the MON-01 activity list or the DIP
> schedule again — which is exactly what the button is for. The replayed slots are all
> upserts, and `_applyTrackerRows` carries `pendingDeltaJson` across explicitly, so a
> replay cannot discard an unsent row edit. Both tests were rewritten to assert the
> real property: the wipe still lands on a device whose inbox cursor was forgotten.
>
> **(e) One page was not "everything".** `pullInbox` took a single page per run while
> the server caps one at 500 outcomes / 50 DIP plans / 100 trackers, so a worker who
> pressed Refresh watched one page arrive under a message promising everything. It
> drains now — but only on that path. Draining is not the default because the only
> honest terminator is an empty page (the shared cursor is pinned to whichever slot
> truncated, so a moved cursor cannot tell "last page" from "more"), and every
> ordinary run would pay a round trip to be told what it already believed. Not free
> on 2G.

| # | Task | Traces to |
|---|---|---|
| 16.1 ✅ | Community selector on the Implementation Plan: required, counted, remembered | M-MON01-010 |
| 16.2 ✅ | `TrackerRowRepository.communitiesWithRows()` | M-MON01-010 |
| 16.3 ✅ | `inbox` joins `refreshableStreams`; the wipe rationale corrected | M-DATA-002 |
| 16.4 ✅ | `pullInbox(drain:)`, drained by `refetchReferenceData` only | M-DATA-002 |

**DoD:** the tool lists nothing until a community is chosen and says so as a prompt
rather than as an absence; picking one narrows the list to it and the choice survives
leaving and reopening the tool; a remembered community with no activities left asks
again instead of answering with somebody else's; and "Get forms and lists again" asks
the inbox from scratch and keeps asking until it goes quiet, while a wipe ordered for
the device still lands.

---

## Phase 17 — MOB-18 Transition Roadmap, and the widget v1 was holding open ✅

Goal: a field worker can add one activity to a community's Transition Road Map, and the
`date_range` widget reserved since the contract froze finally does something.

> Done 2026-08-31. Deviations/notes:
>
> **(a) The tool cost what MOB-08 cost, and that is still the finding.** A `ToolDef`,
> one ARB key, a vendored document and a slice test. No mirror table, no repository, no
> screen, no migration, no second push channel — because the activity goes through the
> review gate, it is an ordinary capture. Two tools added this way now, four phases
> apart, and P-ADR-004 has held both times.
>
> **(b) The timeline is one answer, which is why it is not two fields.** MOB-18's row
> carries `timeline_start`/`timeline_end` as `YYYY-MM` and the web grid renders two
> `month` inputs, so two text fields was the obvious and free option. It loses the only
> thing worth checking about a range: an end before its start is **one** bad answer, and
> two fields are each individually valid and jointly wrong. `date_range` — one property,
> type object — is what the contract reserved for exactly this.
>
> **(c) Reserved was closer to done than expected.** `rendering.py` already declared the
> widget, the matrix already carried it, and this parser already mapped it — the
> matrix-drift test had forced that long ago. Missing were one appearance (`month`), one
> line in `isAnswerable`, and a control. The contract id stays `rendering-v1`: filling a
> reserved slot is the opposite of repurposing one.
>
> **(d) `AppMonthField` is a sibling of `AppDateField`, not a mode of it.**
> `showDatePicker` makes a worker choose a day that a `YYYY-MM` column then discards,
> and a control that asks for what it throws away is the bug this app keeps hunting. So:
> a year stepper and twelve tiles, ≥48 dp, one thumb. **Two** columns, not three — the
> tiles carry full month names and Hausa's are longer, so three across clipped at 360 dp.
> The Hausa walk and the accessibility sweep both gained `/tool/mob-18` for that reason.
>
> **(e) `AppDates` grew the formatters rather than the call site.** `monthYear`,
> `monthName`, `parseMonth`, `formatMonth`. A `DateFormat.yMMMM(locale)` at a call site
> would have been the next Hausa crash — that module exists because `intl` has no `ha`
> and throws rather than falling back.
>
> **(f) Two gates fired and both were right to.** The backend's golden-fixture and
> widget-matrix snapshots failed the moment the document was registered, and
> `_appearanceNames` in `rendering_conformance_test.dart` failed until this build
> acknowledged `month` — it is stated, not derived from the matrix it checks, which is
> the whole point of it.
>
> **(g) A test-finder lesson worth keeping.** `AppMonthField`'s visible label sits
> *above* the row that opens the picker, so `find.text('From')` taps nothing.
> `find.bySemanticsLabel` needs the semantics tree enabled and silently finds nothing
> without it; walking up to the field's own `Column` and back down to its `InkWell` is
> what works, and it is also a reminder that the label and the target are separate nodes
> for a screen reader too.

| # | Task | Traces to |
|---|---|---|
| 17.1 ✅ | `date_range` answerable + `Appearance.month`; `AppMonthField`, `_DateRangeField` | rendering contract §4 |
| 17.2 ✅ | `AppDates.monthYear/monthName/parseMonth/formatMonth` | M-SYS-040 |
| 17.3 ✅ | `ToolDef(MOB-18)` + ARB; corpus re-vendored; bundled seed regenerated | M-MOB18-010 |
| 17.4 ✅ | `mob18_slice_test.dart`; both route walks | M-MOB18-010/020 |

**DoD:** the tool renders from the published document with no status field; a month
range writes `{start, end}` into one property and an end before its start says so on the
end half without blocking the write; the picker never shows a day; a submitted activity
is one `submissions` row and one `outbox_entries` row carrying only the six keys the
document pins; and an untouched timeline is absent rather than two empty strings.
Backend half: `docs/plan/phase-33-transition-roadmap-field-capture.md`.

---

## Phase 18 — MON-03 Transition Tracker, and one tracker screen for two kinds ✅

Goal: the Transition Tracker's rows reach the handset and can be updated offline, the
same way MON-01's have since phase 16 — and without a second copy of any of it.

> Done 2026-08-31. Deviations/notes:
>
> **(a) MON-01's bill, exactly as `BUILD_PLAN.md:2656` predicted.** Phase 17's tool cost
> a `ToolDef` and an ARB key. This one cost a drift migration, a new inbox slot, and the
> parameterisation of six files. The dividing line is not the tool, it is whether the
> record is *proposed* (review gate, ordinary capture, configuration only) or a **live
> server row edited in place**. That prediction was written two phases before there was
> a second such tool, and it priced this correctly.
>
> **(b) One screen, parameterised by kind — the web had already decided this.**
> `TrackerGrid` takes a `kind` and serves all three trackers. Duplicating the
> reconcile-on-read, the stale re-apply, the community selector, the remembered choice
> and the discard wiring in order to change a column list would have been the worse half
> of a decision already made. `TrackerKindConfig` holds everything that differs — stored
> kind, tool code, history path segment, title, editable columns, read-only planning
> columns, remembered-community key — and `TrackerRowView`'s ten named getters collapsed
> to `text(key)` / `fact(key)`. Three constants that hard-coded MON-01's columns were
> deleted rather than copied.
>
> **(c) The remembered community is per kind, deliberately.** The two tools cover
> different work, and inheriting the other's community would open one of them on a list
> the worker never asked for.
>
> **(d) The kind predicate is written once, and the write path had been missed.**
> `_ofThisKind()` is the single place it lives, and every read goes through it. Writing
> the isolation test found the other half: `saveDelta` and `discardPending` looked their
> row up by `rowId` alone, so the transition repository would happily have edited
> MON-01's `row-1` and filed the delta under `mon03_row_update`. The guard is the kind,
> not existence — the distinction a bare id lookup cannot make. Hence `_rowOfThisKind`
> and `_updateRow`, and every by-id touch in the file now goes through one of them. This
> is the argument for writing the load-bearing test instead of trusting the refactor.
>
> **(e) A new inbox key, not a new meaning for `tracker_rows`.** The server could have
> appended transition rows there. This build could tell them apart — but the build in a
> worker's hand today cannot, and it would fail *silently*: transition rows listed inside
> the Implementation Plan looking entirely normal (`activity` and `status` exist on both
> kinds), community counts inflated, and an edit pushing `mon01_row_update` at a
> `TransitionTracker` uuid for a `NOT_FOUND` the worker cannot act on. Contract §7.11 is
> the new slot; §7.8's rule about new keys versus widened enums is now on its second
> application.
>
> **(f) The kind comes from the slot, never from the field.** The server also sends
> `tracker_kind` on each item; the pull ignores it and stamps from the key the row
> arrived on. A row can then only ever be filed as the kind of the endpoint that carried
> it, and no client bug can produce a mis-filed row.
>
> **(g) "Empty page" had to grow with the slot.** The drain terminator stops on an empty
> page, and a page of nothing but transition rows is not a quiet stream. Missing that
> would have stopped Refresh early and left rows on the server with nothing on the
> handset saying anything was missed. There is a test for exactly that.
>
> **(h) `MyActivitiesScreen.rememberedCommunityKey` was deleted, not kept.** It had
> become a second copy of a literal the config owns — the precise drift the config exists
> to prevent. Tests read `TrackerKindConfig.<kind>.rememberedCommunityKey` instead.
>
> **(i) A community's detail screen still counts MON-01's activities only.** MON-03 is
> reached from the tool grid and picks its community inside the tool. A second count line
> was noise on a screen that already carries five; the selector inside the tool is the
> same shortcut in one tap more. Revisit if the pilot says otherwise.
>
> **(j) `mon03_slice_test.dart` deliberately does not re-test the machinery.** It asserts
> only what the config decides — the title, the columns the sheet offers, the tool code
> the delta rides, and that MON-01's rows are invisible here. `mon01_slice_test.dart`
> covers the delta path, the stale flow and the selector once. Two copies would have
> meant two places to fix every change to the same code, which is the thing this phase
> was about avoiding.

| # | Task | Traces to |
|---|---|---|
| 18.1 ✅ | `tracker_rows.trackerKind`; `schemaVersion` 8 + exported schema + generated migration + `v7 → v8` test | M-DATA-001 |
| 18.2 ✅ | `TrackerKindConfig`; repository, history repository, screen and sheet parameterised; `registerFactoryParam` | M-MON03-020 |
| 18.3 ✅ | `MON-03` route branch + `ToolDef`; `transition_rows` consumed and stamped by slot; corpus re-vendored (18 documents) + bundled seed regenerated (16, `1-cc778927fa6a`) | M-MON03-010 |
| 18.4 ✅ | Kind-isolation tests (list, counts, delta code, cross-kind write refusal); `mon03_slice_test.dart`; both route walks | M-MON03-010/020/030 |

**DoD:** `/tool/mon-03` opens the Transition Tracker with its own columns; an edit queues
one `mon03_row_update` delta against its own tracker uuid; the history sheet reads
`…/trackers/transition/history`; **a MON-01 row and a MON-03 row in the same mirror never
appear in each other's list**, and neither tool can write the other's row; a page of only
transition rows keeps a drain going; and `v7 → v8` preserves every mirrored row and its
unsent delta while defaulting `trackerKind` to `implementation`.
Backend half: `docs/plan/phase-34-transition-tracker-mobile.md`.

---

## Phase 19 — Field reporting: REP-01 weekly, REP-02 monthly, REP-05 activity ✅

Goal: a field worker files the three narrative reports of eHA's Reporting Component
workbook from the phone; the Reporting section is populated all year rather than only
during a campaign; an activity report can point at the plan row it reports on.

> Done 2026-09-03. Deviations/notes:
>
> **(a) Three tools for a little more than phase 17's bill.** Three `ToolDef`s, three ARB
> keys, three vendored documents, three slice tests — and, for the first time since
> phase 17, one shared control (`AppWeekField`), one branch the renderer had promised
> and never written (`_DateRangeField` on appearance), one augmentation
> (`ReportingAugmentation`) and one computed rule (`GesiTotalRule`). Still no mirror
> table, no repository, no screen, no migration, no inbox slot: the reports go through
> the ordinary push, and the plan rows the activity picker needs were already on the
> device. `schemaVersion` stays 8.
>
> **(b) A week is stored as its Monday and Sunday, not as `2026-W35`.** The `week`
> appearance changes the *control* — one tap picks a week — and nothing about the
> stored shape: `{start, end}` as full dates, indistinguishable from a plain range. So
> the server, its facts builders and its payload display parse nothing new, and an
> older build that does not know `week` falls back to two day pickers and still files a
> valid period. A `text` with a `YYYY-Www` pattern was rejected (typing an ISO week on a
> keypad, in Hausa), and so was "any day of the week, snapped server-side" (two workers
> picking two days of one week would never see they had filed the same period).
>
> **(c) `AppWeekField` is a stepper, not tiles and not a calendar.** A weekly report is
> about this week or last week, so ◀ Week 35 · 24–30 August 2026 ▶ with a "This week"
> shortcut is the whole interaction. The label is composed in `AppDates.weekLabel` from
> the app's own month names — the same reason `monthYear` exists: `intl` has no `ha`.
> A week crossing a month or a year names both ends in full.
>
> **(d) REP-02's reporting month is a `date` with the `month` appearance**, not a
> `date_range`: a reporting month is one value, and a range control would show From/To
> for it. One tuple entry server-side, one `when` branch here, reusing `AppMonthField`.
>
> **(e) The plan row is a hidden text written by a card, not a `reference` entity.** A
> new entity would touch the contract's entity list, the mirror registry, `nameFor` and
> the web preview for one field — and a `reference` picker writes one answer, where
> this one has to write five (id, title, two dates, status). So `adapt` hides
> `activity_source_id` and `below` puts a card under "Where does this activity come
> from?" listing the community's cached rows of the chosen kind — `TrackerRowRepository`
> for MON-01, the same repository with the transition config for MON-03. The id is
> overwritten on each tap; the header is filled **blanks only**, so a title the worker
> corrected survives a second tap. Switching to `unplanned` lets contract §6 skip logic
> clear the id at submit, which the slice test pins.
>
> **(f) Community is optional for REP-01/02 and required for REP-05, and the
> conformance guard learned the difference.** `a document that asks which community also
> requires one` exists because every community-scoped materializer drops a blank-
> community record after approval. The weekly and monthly reports are project-level
> documents by design (the workbook's own "Locations covered"), their ingest makes a
> Reports Studio instance whose community is nullable, and nothing is dropped — so they
> join MON-04 in the guard's exception set, with the reasoning written beside it. REP-05
> is not excepted: an activity belongs to a community, and LGA/ward derive from it
> server-side rather than being typed twice.
>
> **(g) Two things were found by running it rather than by reading it.**
> `FormSchemaDoc.hasComputedFields` scanned top-level fields only, so a `computed` child
> of a `group` (the GESI total) rendered as the honest "computed" tile because the
> renderer never loaded any rules for the document — now recursive. And the campaign
> gate tests had to grow a tall, *phone-width* viewport: with five Reporting tiles the
> section no longer fits under the other two on 800×600, and at 1200 dp wide the
> two-column tiles scale until seventeen of them overrun 4000 dp before the header is
> even built.
>
> **(h) `photo` is still not rendered, deliberately.** The three documents describe
> evidence in text and photos attach on the web: the handset shows `photo` as a deferred
> tile and the sync envelope carries no media (contract §7.7, `FUTURE_VOICE_NOTES.md`
> gates 2–3). A REP-02 v2 with a photo grid needs those gates first, not a Flutter
> afternoon.
>
> **(i) The option-list seed was re-synced** (`1.7-field-reports`) for the new
> `report_activity_source` list; it also picked up the backend's `closed` flag on a few
> lists, which the loader ignores. REP-06/07 stay DIP-gated and appear beside the
> reports when a plan day lands; `rep_context_gate_test` now pins "hides two among
> five" instead of "empties the section", and the empty state that explained an empty
> Reporting tab is unreachable for it.

| # | Task | Traces to |
|---|---|---|
| 19.1 ✅ | `Appearance.week`; `AppWeekField`; `AppDates.isoWeekStart/isoWeek/formatIsoWeek/parseIsoDate/formatIsoDate/weekLabel`; `_DateRangeField` branches on appearance (month / week / full dates); `date` + `month` → `AppMonthField` | rendering contract §4/§10 |
| 19.2 ✅ | `ToolDef(REP-01/02/05)` + ARB en/ha; `visibleToolsIn` doc; `rep_context_gate_test` re-pinned | M-REP-005/006/007 |
| 19.3 ✅ | `ReportingAugmentation` (week prefill, session-user names, plan-row card) + `GesiTotalRule`; `hasComputedFields` recursive | M-REP-007, FR-M-052 |
| 19.4 ✅ | Corpus re-vendored (21 documents); bundled seed regenerated; option-list seed `1.7`; `rep01/rep02/rep05_*_slice_test.dart`; both route walks gained `/tool/rep-01` and `/tool/rep-05` | P-ADR-004 |

**DoD:** each tool renders from its published document; REP-01 opens with this ISO week
already chosen and writes it as two full dates, Monday and Sunday; REP-02 writes
`YYYY-MM` and prefills the session user's name in both places, blanks only; REP-05
refuses to send without a community, fills its header from a tapped plan row, drops
`activity_source_id` when unplanned, and computes the GESI total; each is one
`submissions` row and one `outbox_entries` row; `flutter analyze` clean.
Backend half: `docs/plan/phase-35-field-reporting-capture.md`.

---

## Invariants checklist (run every session, before closing)

- [ ] No capture flow gained a network call (only `core/sync` + `core/network` import dio).
- [ ] Every new write path lands in the DB before anything else happens.
- [ ] New screens: one primary action, bottom-docked; targets ≥ 48 dp; pictogram + text.
- [ ] New strings exist in **both** ARB files; no hardcoded user-facing text.
- [ ] Errors shown to users are plain-language and localized; raw reasons only under "details".
- [ ] Status chips use `SyncStatusChip` — no ad-hoc status colours.
- [ ] Drafts autosave; kill-and-resume verified for any new capture surface.
- [ ] `flutter analyze` clean; tests green; no new dependency without a licence check.
- [ ] Any drift schema change ships with an exported schema snapshot + migration test (from the first post-Phase-1 change).
- [ ] CI green (analyze + test + ARB parity + APK size step) before ticking a phase.

**On the APK size budget** (changed 2026-07-28, Phase 6). M-NFR-006's 40 MB is
kept as a **target that is reported and warned on**, not a build failure. Only
a **150 MB per-ABI ceiling** fails CI.

Measure the artifact a handset actually installs — one ABI, not the three-ABI
fat APK the gate used to weigh (71.5 MB, which would have failed every run
while the real download was 25 MB). Against that, a phase's worth of Dart adds
a megabyte or two, so a hard 40 MB line fails on ordinary growth and teaches
everyone to skip the red. The warning keeps the number in front of whoever
reads the run, one release before it matters, and judging the actual figure is
a release decision at 12.2 — made by a person who can weigh it against the
connections the fleet is on.

**The ceiling is a catastrophe backstop, not a bloat gate.** At 150 MB it sits
six times above the current build, so it only catches a build that is wrong in
*kind*: a debug artifact shipped as release (230 MB), an unpacked asset tree.
A merely bloated release — a stray 50 MB blob, tree-shaking silently off —
sails through it. That is the accepted trade: nothing automated will stop
bloat, so 12.2 and the warning are the whole of the defence, and both depend
on a person reading the number.

Baseline at Phase 6: 21.5 MB armeabi-v7a · 25.2 MB arm64-v8a · 27.1 MB x86_64.
At Phase 7: 21.7 · 25.4 · 27.3 MB — a phase of pure Dart costs ~0.2 MB per ABI,
which is the growth rate the relaxed budget was set against.
At Phase 8: 21.7 · 25.5 · 27.4 MB (+0.1 on two ABIs, nothing on the third) —
three tools that were already rendering cost almost nothing, which is the point
of a document-driven renderer.
At Phase 9: 22.1 · 25.8 · 27.7 MB (+0.4 / +0.3 / +0.3). Larger than the usual
per-phase Dart, and the reason is legible: `image_picker` is the first new
dependency since Phase 2, and a platform plugin brings native code with it.
Still comfortably inside the 40 MB reported target, so nothing to weigh yet —
but it is the first phase whose growth came from a *dependency* rather than from
code, which is the growth worth watching at 12.2.
With branding: 22.3 · 26.1 · 28.0 MB (+0.2 / +0.3 / +0.3). Launcher and splash
rasters across five density buckets, plus the two Flutter brand assets — about
300 KB of PNG, which is what a real icon costs. Worth naming because it is the
second thing this phase spent on images rather than on code.
At Phase 10: 22.3 · 26.1 · 28.0 MB — **unchanged**, to the tenth of a megabyte.
Two tools' worth of capture surface, a cross-check engine and a conformance
harness, and the figure did not move: the renderer is document-driven, so a new
tool is mostly a new document.
At Phase 12: 22.8 · 26.5 · 28.5 MiB (+0.5 / +0.4 / +0.5). **The release decision
M-NFR-006 asks for is: accept.** A worker on armeabi-v7a downloads 22.8 MiB and
on arm64 26.5 MiB, against a 40 MB reported target — 43% and 34% of headroom
respectively, with no dependency added this phase. Nothing here needs weighing
against a metered connection that was not already weighed at Phase 9.

Two notes on the figure, because both were nearly got wrong:

* **`flutter build` reports decimal MB, this table is MiB.** The build log says
  "23.9MB" for the same artifact this row calls 22.8 — a 1.1 difference that
  reads exactly like a phase of unexplained bloat if the two are compared
  directly. Compare bytes.
* **~0.1 MB of the growth is the R8 keep rules** added in 12.2 (see below).
  Keeping WorkManager's reflectively-constructed Room implementation costs a
  little shrinking, and the alternative is an app that does not start.

At Phase 11: 22.3 · 26.1 · 28.0 MB — **unchanged again**, which for a phase titled
"media pipeline" is worth pausing on. It cost nothing because the media code
landed in Phase 9 (that is where `image_picker`'s +0.4 MB shows up), and because
this phase turned down `battery_plus` and `package_info_plus` and never needed the
plan's `camera`. **The number to watch at 12.2 is still a dependency, not code** —
two phases of pure Dart have now cost zero.

## Phase 19.1 — Sectioned tools walk forward: Next, not Done ✅

Reported from the field (2026-09-03) on MON-02: the supervision visit "did not conform"
to Community Mapping, and the focus-area section wanted a *Next* rather than a *Done*.
Both tools are `sectioned`; what differed was the round trip. MON-02's 13 preset focus
areas are one card each, and every card ended in Done → back to the list → tap the next
card, while each section ended in Done → back to the hub → tap the next section. That is
26 extra taps on a visit, and it is why the tool felt like a different design.

> Done 2026-09-03. Two screens changed, no contract change, no migration:
>
> **(a) `RepeatableItemScreen` walks the cards.** With a card after this one the primary
> action is **Next** (validate, then the list opens the next card) and **Done** steps down
> to the secondary slot; on the last card Done is primary. The walk is driven by
> `RepeatableCardList._openEditor` looping on the card's result — not by the card
> replacing itself — so the blank-card clean-up still runs for every card left, and an
> index only advances when the card it left was kept. Applies to every card list
> (MON-04 attendees included), which is the point: one behaviour, not a MON-02 special.
>
> **(b) `SectionEditorScreen` walks the sections.** Same rule: Next until the last
> section, Done on it; `_openSection` on the hub loops the same way. Back always returns
> to the hub, so the hub's "where was I" tile and per-section ticks are unchanged, and
> `sectioned` mode still fires no completion edge (the documented limit, still pinned).
>
> **(c) Tests** — the MON-02 slice walks three cards and two sections on Next; the MOB-04
> and hub tests that tapped Done on a first section now tap Next and go Back.
> `flutter test` 833 → 834, analyze clean.

## Phase 20 — Attendance names its activity; the payment sheet reaches the handset ✅

Asked for (2026-09-09) with the backend's phase 39. Three changes, and they are one:

**(a) Attendance moved to Reporting, and gained the activity anchor.** MON-04's tile
sits under **Reporting** now, beside the activity report that cites its sheet and the
payment sheet validated against it. `ToolDef.categoryOverride` carries that; the
workbook code stays `MON-04`, because the code is the tool's identity on the wire
(`mon04_attendance`) and renaming it to tidy a grid would break a contract. The
session header asks REP-05's question with REP-05's three answers — an Action Plan
row, a Transition Road Map row, or an activity nobody planned — from the same option
list (`report_activity_source`), on **document v2**.

**(b) `PlanRowCard` is shared, not copied.** It served REP-05 alone; three tools now
ask the same question, and they must agree on the answer because the server matches an
attendance sheet to a payment sheet on exactly that row id. Lifted into
`lib/features/capture/presentation/plan_row_card.dart` and parameterised by the
properties it writes — REP-05 writes `start_date`/`end_date`, MON-04 and REP-03 write
`activity_start`/`activity_end`. What does not vary: the id is overwritten, everything
else is blanks-only.

**(c) REP-03, the payment sheet.** Shaped like the attendance sheet because the server
validates one against the other: every payee must be on the attendance for that
activity, and there may not be more payees than attendees. So the tool exists to make
that check pass while the worker can still fix it — the shared picker, the two field
rules the server also applies (a NUBAN is ten digits, an amount is whole naira), and a
card that **copies the people from the attendance this device captured** into an empty
payee list. Names then match byte-for-byte, which is the difference between a sheet
that lands and one rejected over a spelling.

> Done 2026-09-09. No migration, no new table, no inbox slot.
>
> * `tools.dart` — `ToolDef.categoryOverride`; MON-04 → Reporting; REP-03 added
>   (phase 20, project-scoped, not opt-in, not DIP-gated) with ARB labels in both locales
> * `plan_row_card.dart` — the shared picker; `ReportingAugmentation` shrank to use it
> * `MonitoringAugmentation` — `adapt` hides the row id, `below` renders the picker
>   under the source question; the paper path reads the anchor **at tap time** (a form
>   autosaves silently, so nothing rebuilds when a row is chosen) and hands it to
>   `AttendanceSheetScreen` → `queueSheet` → step 4 of the upload
> * `PaymentAugmentation` + `AttendanceSourceRepository` — the picker, the two blockers,
>   and the prefill. Drafts count as attendance here: the two captures happen minutes
>   apart at one venue, and waiting for a submit would make the aid useless
> * corpus re-vendored (21 → 23 documents), bundled seed regenerated
> * `flutter test` 842 → 859, `flutter analyze` clean, ARB parity held
>
> **The device does not attempt the subset check.** It holds only its own captures, and
> the sheet is checked against the server's committed session, which may hold rows
> another device filed. A handset refusing a payee it cannot see locally would block
> correct sheets — the same reason MON-04's duplicate assist warns rather than blocks.
>
> **Found by running it.** Two tests wanted the camera screen, which needs a device
> camera and hangs under `flutter test`. The queue's own body is asserted in
> `test/core/attendance_sheet_test.dart`, where the queue already has a harness (a fake
> adapter that now records each request body), and the widget test pins only that the
> paper-path card still renders on v2. Also: a `blocks` message is *counted* on every
> keystroke and *rendered* after Send, so a field-rule test taps Send first.

## Phase 20.1 — A sheet from the gallery, and a look at it before it goes ✅

Asked for (2026-09-09) on top of phase 20: select a sheet already on the phone as well
as photographing one, and let the worker preview and confirm — with some enhancement —
before it is sent.

**(a) The gallery, for almost nothing.** `image_picker` was already a dependency and
already supports it, and on Android 13+ it goes through the system Photo Picker, which
grants the one chosen file and nothing else. So there is **no new permission** and no
manifest change. That mattered: this app removed `RECORD_AUDIO` rather than hold a
permission with no feature behind it, and a blanket photo-library grant would have been
the same mistake in reverse. The 2000 px / quality-85 cap applies to a gallery pick
too, because an old photograph on the phone can be far heavier than a fresh capture.

**(b) A review step, which is the real change.** A photograph used to be queued the
instant the picker returned, so the first person to see whether the rows were readable
was a reviewer on the web, hours later, with no way to ask for another. Now the sheet
opens in `SheetReviewScreen` first: pinch to zoom, rotate, crop, a "sharpen for
reading" toggle, then **Send this sheet** or **Take another** — which reopens the same
source rather than dropping the worker back on the list with nothing for their tap.

**(c) Page detection went to the server, deliberately.** Every on-device scanner wraps
a native edge detector, and the mature one — `cunning_document_scanner` — wraps
Google's ML Kit: a proprietary binary inside an app organizations build for themselves,
and one `tool/licence_audit.py` explicitly cannot see inside ("says nothing about the
native code a plugin vendors"). The Apache-2.0 alternatives were two years stale
(`edge_detection`, which would also pin the host project's Kotlin version) or
effectively unused (`flutter_edge_detection`, 4 likes, undocumented native half). The
server already runs OpenCV, already deskews, and is already audited — so it now finds
the page corners and squares the perspective, and the handset keeps the half that needs
a person's eye.

> Done 2026-09-09. One new dependency, no native code, no new permission.
>
> * `image: ^4.9.2` — MIT, pure Dart. `tool/licence_audit.py` clean
> * `lib/core/media/sheet_edits.dart` — `SheetEdits` (quarter turns, a fractional crop
>   rect, the scanner-look flag) and `applySheetEdits`, on a `compute` isolate because
>   decoding and re-encoding a 2000 px JPEG drops frames on these handsets
> * `lib/features/monitoring/presentation/sheet_review_screen.dart` — the review step
>   with a four-corner crop overlay
> * `attendance_sheet_screen.dart` — a source sheet (camera / gallery), then the review
> * 17 ARB keys in both locales
>
> **The edits are a value, never a mutated buffer.** Every preview re-renders from the
> photograph as taken, so two rotations and a crop are repeatable and there is always a
> way back to the original. Rotating clears the crop: a rect measured against the old
> orientation would otherwise keep a region a quarter turn from the one chosen.
>
> **The scanner look is a toggle, not a rule.** The server applies CLAHE of its own,
> and stacking another lift on a faint pencil signature buries it. On by default
> because most sheets are photographed indoors; the worker sees the effect before
> deciding.
>
> **Found by testing it.** `compute` copies its payload across the isolate boundary, so
> the list that comes back is *never* the one that went in — a first cut detected "this
> file is not a photograph" with `identical()`, and the check was silently always
> false. `applySheetEdits` now returns a `SheetEditResult` carrying a `decoded` flag.
> Also: `pumpAndSettle` can never settle a screen showing a progress indicator while a
> real isolate runs, so the widget tests drive `runAsync` and pump explicitly.

## Phase 21 — The paper payment sheet ✅

Asked for (2026-09-10): the payment tool should let a worker capture the *physical*
payment sheet, filled in with the attendees, just as MON-04 does.

Until now REP-03 on the handset meant typing every payee: name, designation, phone,
account name, NUBAN, bank, amount. At a venue, next to the people waiting. The record
that actually exists there is a printed page they have signed, so now it can be
photographed and handed in — and mobile's role ends at the photograph, for the same
reason it does on an attendance sheet and a stronger version of it: a page of bank
details is the last thing to transcribe on a 5-inch screen.

> Done 2026-09-10. No new dependency, no migration, no new permission.
>
> * `PaymentAugmentation` gains a **"Paid on a paper sheet?"** card, hung off
>   `activity_title` — the field the park endpoint requires, so a sheet can never be
>   photographed before the activity it pays for has a name. Read at **tap** time, not
>   build time: a form autosaves silently, so a card that read the title in `build`
>   would be several keystrokes stale (the bug MON-04's card shipped with once)
> * refused with a reason unless the activity **and the community** are chosen — they
>   are what finance matches the sheet against, so a photograph without them could not
>   be checked at all
> * `AttendanceSheetScreen` → **`SheetCaptureScreen`**, parameterised by `parkPath`
>   plus title/explainer/empty-body overrides. One screen for both sheets because the
>   capture is identical — hold the page up, photograph it, check it, hand it in — and
>   duplicating it over two strings would mean fixing the next camera bug twice
> * `queueSheet(parkPath:)` and the uploader route per sheet kind. The destination
>   travels inside `contextJson` under `_park_path`, which the uploader **removes
>   before sending**: a column would mean a schema migration for one string, and a
>   plain body field would be a routing hint the server never asked for. A row queued
>   before the key existed is an attendance sheet, which is what it was
> * `flutter test` 874 → 878, `flutter analyze` clean, ARB parity held (5 keys × 2)
>
> **Found by testing it.** The generalised capture screen kept MON-04's empty-state
> copy, which promises "a reviewer will type it in" — and for a payment sheet that
> reviewer is specifically finance. A widget test looking for the wrong words caught
> it, and `emptyBodyOverride` is why the first thing a worker reads on that screen is
> now about the sheet in their hand.
>
> **The two queue classes now understate what they do.** `AttendanceSheetQueue` and
> `AttendanceSheetUploader` carry both kinds of paper. Renaming them across eleven
> files mid-feature would be churn in a review about something else, so the docstrings
> say so instead — deliberately, and recorded here so the next person does not have to
> wonder whether it was noticed.

## Phase 22 — A sheet is a bundle of pages ✅

Asked for (2026-09-10), with a real form attached: *"the payment sheet and attendance
to be uploaded by a user might [be] multiple pages for an activity how do we adjust to
capture this"* — `1.1.9 Dambam WDC Deployment payment Form`, Bauchi/Dambam,
17–18/10/2025. **160 payees over sixteen continuation sheets of one activity.** Ten
rows a page, the header re-copied by hand on every one, `S/No` running unbroken
1 → 160, and no total printed anywhere on any page.

Phases 20 and 21 both recorded "one photograph per sheet" as a deliberate choice. This
bundle is the counter-evidence, and on the payment route it did not merely record
oddly — it **could not be paid**. Sixteen photographs became sixteen records on the
server, and a payment sheet is matched against an attendance session no other sheet has
claimed; so the first page's sheet took the activity's one session and the other
fifteen were held in `awaiting_attendance` for ever. 150 people, unpayable by the route
built to pay them.

So the unit is the **sheet**, and a sheet has pages.

> Done 2026-09-10. No new dependency, no migration, no new permission.
>
> * **`contextJson` gains `_bundle` and `_page`**, beside `_park_path` and removed the
>   same way before sending. A column would have meant a schema migration and a fresh
>   generated-migration fixture for two values, and neither is a field the server asked
>   for. A row queued before these existed carries neither and is keyed by its
>   **digest** — a bundle of one, which is exactly what it is. Not keyed on `null`:
>   that would have collapsed every old row into one bundle and handed two unrelated
>   sheets in as a single record, the mirror of the defect this phase fixes
> * **the uploader splits into two passes.** Steps 1–3 (upload url, PUT, confirm) stay
>   **per page**, so sixteen pages go up independently and a page that fails is retried
>   alone — nobody re-photographs a sheet because page 14 dropped. Step 4 is **per
>   bundle**: `source_images` carries every page in order and the server returns one
>   record id, which is written onto *every* page of the bundle because that id is the
>   state machine
> * **when to hand in** is the rule worth reading twice. A page still on its way holds
>   the sheet back — parking half a sheet would show a reviewer a disbursement that is
>   silently still growing. A page that has **run out of retries** does not hold it
>   back, or one unreadable photograph strands fifteen good pages for ever, which is
>   the opposite of what per-page upload was for. And a page confirmed **after** the
>   record exists is **appended** (`POST /{attendance,payment}-extracts/{id}/pages`)
>   rather than parked as a second sheet — that is the re-shot page and the sixteenth a
>   handset could not get up before the signal went
> * **`SheetCaptureScreen` photographs pages into one sheet.** The button counts
>   ("Photograph page 5"), the list groups pages into sheet cards with a page count,
>   and **"Start a new sheet"** exists because without it the next register would join
>   the last one — two registers merged into one record is a worse error than two
>   records for one register
> * **pages can be reordered until the sheet is handed in, and not after.** The paper's
>   own corner numbers are not read: that bundle's sixteenth page is written "9", so
>   the order the worker confirms is the order the server numbers by. Once it is in,
>   the server's numbering is what the reviewer's page rail counts from, and renumbering
>   on the phone would disagree with it
> * `appendPathFor()` derives the append route from the park route rather than storing
>   it — two views of one fact, and a row holding both could disagree with itself. A
>   test pins that a payment bundle cannot append onto an attendance extract: a page of
>   account numbers arriving in the wrong tool would be a financial-PII leak
> * `flutter test` 878 → **892** (8 uploader/queue tests + 6 on the capture screen),
>   `flutter analyze` clean, ARB parity held (7 keys × 2, 556 each)
>
> **The server had to move first, and the reason is a permission.** `add_page` was
> gated on the reviewer's permission — right for the web, and it made the offline
> ending impossible: `park` deliberately needs neither `manage_monitoring` nor
> `manage_payments`, because the person holding sixteen sheets of paper is the officer
> who collected them, so demanding that permission to *finish* the same bundle would
> mean the only people who could complete a sheet are the ones who were not there. The
> server now also accepts an append from **the device that parked the bundle**, while
> the bundle is still `uploaded`. The window closes the moment a reviewer starts, and
> the refusal is `FORBIDDEN` — permanent, so the page stops retrying and is surfaced to
> the worker with the reason instead of looping against a window that has shut.
>
> **Found by testing it.** The first version of the "a page out of retries does not
> strand the others" test burned the retries with an unscripted call, which is a
> *local* failure — not permanent, so the page stayed `pending` and correctly held the
> sheet back. Reaching `needsAttention` in one pass needs a refusal the server would
> repeat (`VALIDATION_ERROR`), which is the distinction the uploader has drawn since
> Phase 5 and the test now uses on purpose.
>
> **The fake-async trap, for the fourth time in this project.** The new capture-screen
> widget test hung rather than failed, and the cause was the one `storage_screen_test`
> already has a paragraph about: a `testWidgets` body runs under a fake clock, so real
> async I/O never completes. Two levels needed `tester.runAsync` here, not one — the
> screen's own `_load()` (file `stat`s per page plus a drift query) **and the test's
> own fixture writes**, which is where the time went: the fixture runs before the first
> line of the test, so nothing printed and nothing timed out. It is written down in the
> new file's own comments, because the lesson keeps costing the same half hour: the
> symptom of this mistake is silence, not a failure, and the place to look is any
> `await` of real I/O that is not inside `runAsync`.

## Phase 22.1 — Photographs to send, from the More tab ✅

Asked for (2026-09-15), after a sheet photographed on the handset did not appear on the
web: *"the mobile currently does not have a place that show the photographed images as
waiting to be sent outside of the tool. I need a place where user can go and see images
that have not yet synced to the backend and repush them manually."*

The gap was real and it was ours. A photograph rides no submission, so My Work never
listed it; Storage showed a *count*; and the only screen that showed a sheet's progress
was the capture screen inside the MON-04 or REP-03 form it was taken in. Close the form
and the register was still on the phone, still on the retry ladder, and invisible. The
day this was asked, four pushes of one sheet had been refused by a server that had not
published the schema version — and nothing on the handset showed a worker that.

> Done 2026-09-15. No new dependency, no migration, no new permission, no schema change.
>
> * **`PendingSheetsScreen`** at `/photos`, from More (with a hint line) and from a
>   "See the photographs" link under Storage's waiting/attention figures. Lists every
>   bundle with a page not yet `parked`, newest first, grouped as sheets — kind
>   (attendance / payment), activity title, page count, plain-language state, the date
>   photographed, and a decrypted thumbnail of the first page (tap for pinch-zoom).
>   Handed-in sheets are deliberately absent: the server has them, and a list that
>   mixed "done" with "still here" would make a worker read every card.
> * **"Send now" is offered on a *waiting* sheet too**, unlike the capture screen's
>   "Send again", which appears only once a page has given up. A worker came to this
>   screen because waiting was not good enough. It is `retryBundle` + `syncNow()` —
>   local rows and a run request; the screen holds no `ApiClient`, like every
>   capture-side screen.
> * **"Send all now"** is a new `AttendanceSheetQueue.retryAllHeld()`, wider than
>   `retryAllStranded()` on purpose: it also clears a deferred sheet's `nextAttemptAt`,
>   because "now" has to beat a ladder that may be 30 minutes out.
> * A sheet whose bytes have been pruned says so and gets **no** send button — there is
>   nothing left to send, and a retry would only fail again.
> * The raw server reason stays under "Details" (M-UI-006). It is worth having there:
>   "No published schema for mon04_attendance v2" is exactly the sentence a
>   supervisor needs to hear over the phone.
> * Refreshes on `SyncEngine.runs` completing rather than a drift `watch()` — the
>   My Work shape, for the My Work reason.
> * `test/widgets/pending_sheets_screen_test.dart`: grouping and exclusion of handed-in
>   sheets, "Send now" reviving a stranded row, "Send all now" clearing a deferred one,
>   the pruned case, and the empty state. Same `runAsync` discipline as Phase 22.

## Phase 22.2 — A sheet that can never be sent: refused at the camera, discardable ✅

Reported from norm-dev (2026-09-23): *"I have the photographs to send with one image not
sending."* It was a payment sheet filed as coming from the Action Plan with **no plan
row picked**. The picker was empty because of a backend gap that is fixed now (backend
`1b80c44`: a tracker follows its approved plan). The photo uploaded fine, but hand-in
was refused (`POST /payment-sheets` → 400, *"Pick the plan row this activity comes from,
or mark the activity as unplanned"*). The missing row is frozen into the page's
context, so "Send now" asked the same refused question again, and the card had no other
action.

> Done 2026-09-23. No new dependency, no migration, no schema change.
>
> * **Refused before the camera.** `PlanRowCard.lacksRow(kind, rowId)` is true for
>   `action_plan`/`transition_roadmap` with no row. Both paper paths (MON-04's
>   "Signed on paper instead?" and REP-03's "Paid on a paper sheet?") ask it before
>   opening `SheetCaptureScreen` and say why in a snackbar (`sheetNeedsPlanRow`).
>   `unplanned` needs no row and still opens the camera.
> * **Discard** on every held sheet in Photographs to send, behind a confirmation.
>   It is `AttendanceSheetQueue.discardBundle`: it deletes the row, then the vault
>   file, for every page not yet `parked`. Parked pages are on the server already and
>   stay. It is offered on a pruned sheet too, which before this could never be
>   cleared. Bytes already uploaded stay in MinIO unreferenced (no media delete exists).
> * The uploader's `_write` returns the old row instead of throwing when a row has
>   gone, so a discard mid-run cannot break the drain. That interleaving is not tested.
> * The card's actions are an `OverflowBar`: Details + Discard + Send now overflowed a
>   320dp phone in Hausa by 327px as a `Row` (checked by reverting it under the test).
> * Tests: `attendance_sheet_test` (discard removes held pages and files, keeps a
>   parked one), `pending_sheets_screen_test` (cancel keeps, confirm removes, pruned
>   sheet discardable, narrow Hausa fits), `rep03_payment_slice_test` and
>   `mon02_mon04_slice_test` (planned + no row refused, unplanned opens).

## Phase 23 — The team files its own DIP days; the header stays on the web

Asked for (2026-09-16): *"the mobile needs a tool for field users to provide their
daily implementation plan."* Until now MOB-13 was web-owned end to end and the handset
saw only the approved schedule (M-MOB13-010). Decisions taken with Salim before
building, in the backend session that shipped the server half (its phase 44): **days
only** — the round, ward and team code stay the supervisor's, on the web; the
**generic review queue**, not the planner's sign-offs, approves each day; both repos
in one go.

> Backend contract this build consumes: sync contract §7.15 (`mob13_day_plan`, the
> inbox's new `dip_plans` key, the three push refusals), rendering contract §5
> (`entity: "dip"`), corpus 23 → 24 (`mob13_day_plan.v1.json`). Re-vendored here with
> `tool/sync_rendering_corpus.sh` + `tool/build_form_schema_seed.py`.

| # | Task | Traces to |
|---|------|-----------|
| 23.1 | `MOB-13` tile in Mobilization: `schemaCode: mob13_day_plan`, `projectScoped`, **not** `dipGated` — it files the days the gate waits for | M-MOB13-020 |
| 23.2 | `DipPlans` mirror (schema **v9**, `createTable`), fed by the inbox's `dip_plans` key; upsert-only, counted in the empty-page check; never folded into `dip_days`, which *is* the approved schedule | §7.15, §7.11 |
| 23.3 | `dip` reference entity: mirrored, picked from `DipPlans` narrowed to the active project, labelled "IPD 2026 · T-04 · Kabuga" with the status appended while unapproved; the same label on resume (`nameFor`) | rendering §5 |
| 23.4 | Tests: `dip_plans_test.dart` (tile flags, picker filter/order/labels, resume), `migration_test.dart` v8 → v9 keeps a cached day; seed test picks up the new document | — |

Notes:

* **Why a second table and not a status column on `dip_days`.** Every reader of
  `dip_days` assumes a cached day is an approved day — `rep_context_gate_test`
  pins that as a contract fact — and My Schedule flattens the table with no status
  check. A header stream that carries no days cannot go there without teaching
  every reader a new question.
* **Why the tile is not DIP-gated.** REP-06/07 hide until a day is cached; this is
  the tool that gets one filed. Gating it on its own output locks the door from the
  inside.
* **Push refusals** (`DIP_NOT_FOUND`, `DIP_DAY_DATE_TAKEN`, `HEADS_WITHOUT_SCATTERED`)
  ride `errors[].code` like §7.4's and surface in My Work through the existing
  rejection path; nothing new to render. `DIP_NOT_FOUND` after a header was deleted
  on the web is the device's only signal — the stream sends no tombstones.
* The approved day comes back on `dip_schedule` **once the plan is approved on the
  web**, shaped like a planner-authored day plus `source: "field"` and
  `captured_by: {id, name}`, and unlocks the tally and non-compliance tiles the
  same way.
* **One date, one day per field user.** Under a header every team member files their
  own day plans, so a `dip_schedule` plan can list several days for one date. Asked
  for on 2026-09-17 ("show the owner's name on each day"): My Schedule's card says
  "Planned by <name>" beside the ward and team, and the REP-06/07 day picker labels
  the day "05 Oct · Kofar Mata · <name>" — the same string on resume. Read from
  `captured_by` in `DipDays.payloadJson`, so no schema change; a planner-authored
  day carries no owner and stays plain. Filtering to the signed-in worker's own days
  was the other option and was not asked for. (`dip_plans_test.dart`, group "a day
  carries its owner".)

## Phase 24 — Was this day achieved? The day outcome, from the schedule card

Asked for (2026-09-17): *"can we add a status that tracks if a day has been achieved so
one knows the daily implementation status."* Server half shipped as backend phase 45
(sync contract §7.16, W-MOB13-060). Decisions taken with Salim: the **field user records
it on the handset**, offline; Achieved / Partially achieved / Not achieved + a reason from
`day_outcome_reasons` (required unless achieved) + comment; any user in the plan's scope
may mark any of its days; a supervisor corrects on the web.

| # | Task | Traces to |
|---|------|-----------|
| 24.1 | `DipDays.pendingOutcomeJson` + `pendingSubmissionId` (schema **v10**); the recorded outcome itself rides `payload_json` (`outcome`, `implementation_status`) — no columns for it | §7.16 |
| 24.2 | `PullService._applySchedule` carries the two pending columns across every upsert, as `_applyTrackerRows` does — otherwise a pull wipes an unsent outcome | M-MOB13-030 |
| 24.3 | `DayOutcomeRepository` on the `TrackerRowRepository` pattern: one carrier `mob13_day_outcome` per save (`{dip_day, outcome_version, status, reason_code, comment}`, `projectId` from the row), previous carrier removed, `reconcile()` folds an accepted edit in and adopts `current_row` on `STALE_ROW_VERSION`, `needsReapply` | M-MON01-030 |
| 24.4 | `DipDayView.outcome` / `implementationStatus` / `pendingOutcome` / `shownStatus` / `hasArrived`; `_OutcomeChip` (icon + word, no sync colour; "· Sending" while pending); "Record outcome" / "Change outcome" button from the day's date onward, on upcoming and earlier days | M-MOB13-030 |
| 24.5 | `DayOutcomeSheet` modelled on `RowUpdateSheet`: `BigSegmented` status, `ChoiceTile` reasons from `OptionCatalog.choicesOfList('day_outcome_reasons')` (shown and required unless Achieved), comment, re-apply notice | FR-M-018 |
| 24.6 | Seeds: option fixture copied with `_meta.version` `1.8-day-outcome` (62 lists); corpus 24 → 25 and schema seed re-vendored | — |
| 24.7 | Tests: `day_outcome_test.dart` (carrier shape, pending wins over a pull, accepted folds in, stale adopts `current_row`, discard, `hasArrived`), `migration_test.dart` v9 → v10 | — |

Notes:

* **Why the schedule gets a writer.** `DipDayRepository` stays read-only — a device must
  never edit a plan three people signed. The outcome is not the plan; it is the team's
  answer about it, and it travels as a delta the server applies under its own rules.
* **"Today" is the device's date on the card and the server's local date at push.** A
  clock a day ahead costs one needs-attention (`DAY_NOT_REACHED`) with a message to
  record on the day; no tolerance window on either side, so the rule stays crisp.

## Phase 25 — My Schedule is mine, and one date at a time ✅

Asked for (2026-09-19): *"a user should only see his daily plan, not the entire DIP plan
for that day … and a filter should be available to select a date."* One header carries a
day per field user per date (contract §7.15) and the inbox delivers the team's, so this is
a **read-time filter** in `DipDayRepository`, beside the assignment scope and for the same
reason never a delete.

| # | Task | Traces to |
|---|------|-----------|
| 25.1 ✅ | `DipDayView.capturedById` + `isOwnedBy(userId)`: a field day is its filer's; a planner day (no `captured_by`) is the team's and so everyone's; a null user id hides nothing | §7.15 |
| 25.2 ✅ | `upcoming` / `past` take `ownerId`; new `onDate(date, ownerId)`; one shared `_visible` predicate | M-MOB13-010 |
| 25.3 ✅ | `ScheduleScreen` reads the session user's id and passes it; app-bar date picker (± 1 year) → `_DateFilterChip` + that day's cards or `scheduleEmptyForDate`; "Planned by" shown only for a day that is not the worker's own | FR-M-022 |
| 25.4 ✅ | `emptySchedule` reworded from the team's plan to the worker's days (en + ha); `schedule_mine_test.dart` | — |

Notes:

* **Why the planner's day stays.** It has no owner; hiding it would empty the schedule for
  a team whose days are all web-authored. If eHA later assigns planner days to people, the
  filter is one predicate away.
* **Owner key (2026-09-19, later the same day).** The backend now assigns every web day
  to a field user (W-MOB13-070, contract §7.17) and sends `assigned_to` on every day,
  keeping `captured_by` as an alias. `DipDayView` reads `assigned_to` first and falls
  back to `captured_by`, so either server names the same owner.
* **Not done here:** the REP-07 `dip_day` picker still offers every day in scope. A tally
  against a colleague's day is probably wrong too, but nobody asked, and narrowing a picker
  that a draft already resolved through needs its own look.

## Phase 26 — The campaign day, executed as it happens (REP-07 v2, REP-06 v2) ✅

Backend phase 47 (2026-09-19). Asked for: *"the house to house tally tool should be
broken into sections … record the Zero Dose children immunized per household …
child absent and non-compliance should be recorded there and then too … [out-of-house]
should also be a section like house to house where users keep tallying and later see it
in the summary section before submitting the day work."* The published `rep07_tally` v2
is a sectioned workspace and the renderer follows the document; the handset work is the
counter sequence learning to render whatever card the document gives it.

| # | Task | Traces to |
|---|------|-----------|
| 26.1 ✅ | Re-vendored corpora: rendering documents (`rep07_tally.v2`, `rep06_noncompliance.v2`, `widget_matrix` with `max_field`), cross-check fixtures 07–12, the bundled seed at v2 | contract §4/§7, §7.4 |
| 26.2 ✅ | `campaign_crosschecks.dart` mirrors the five v2 rules (`ZERO_DOSE_EXCEEDS_IMMUNIZED`, `MISSED_EXCEEDS_UNIMMUNIZED`, `MISSED_REASON_REQUIRED`, `UNKNOWN_SITE_TYPE`, `REVISIT_UNKNOWN_HOUSEHOLD`) and `householdMark` (√ R N Rx —); conformance test lists them | M-REP-002 |
| 26.3 ✅ | `FieldConstraints.maxField` (`constraints.max_field`) parsed; the stepper honours it everywhere via `siblingCap` | contract §7 |
| 26.4 ✅ | `counter_sequence` children-driven: `n` auto-numbered, every `integer`+`stepper` child a 72 dp stepper, every other child rendered through `FieldView` with the card as scope (so the NC-1 reason unfolds on `visible_when`), a totals slot per stepper, the derived mark on the card, page height sized to the card; v1's implicit immunized ≤ under-5 cap kept as a fallback | M-REP-001, M-REP-010 |
| 26.5 ✅ | `rep07_day_summary_v1` (`CampaignDaySummaryRule`): households, under-5, immunized, coverage, marks by site, zero-dose bands, absent, non-compliant, the revisit strategy line, the vial balance — from the draft, before Submit | M-REP-010 |
| 26.6 ✅ | `CampaignAugmentation`: v2 properties addressable and containered; `REVISIT_UNKNOWN_HOUSEHOLD` asked with the household list beside the row (the augmentation keeps its session from `prefill`); under `revisits`, one-tap adds for flagged households without a row; under REP-06's `rows`, one-tap adds from this device's own tally for the day (`TallySourceRepository`) | M-REP-003, M-REP-010 |
| 26.7 ✅ | Section hub tiles say how many entries an *add-to* list section holds (a `preset_items` list is excluded — its length never changes); en + ha strings for the sites, the day summary and the revisit prompts | M-UI-004 |
| 26.8 ✅ | `rep07_tally_v2_test.dart` against the vendored v2 document; `campaign_marks_test.dart`; the v1 tally test still green | — |

Notes:

* **The document is the seam, still.** Nothing here knows the v2 field names except two
  fallbacks kept for the v1 document (the `children_u5`/`children_immunized` ceiling and
  the "Houses / Under 5 / Immunized" wording) and the tally's own copy (household /
  site titles, empty-state verbs). A third counter sequence in a future document renders
  with its own labels and no code change.
* **`children_immunized` on a site card** shares its property name with the household
  card's; `containerOf` maps it to households, and a site stepper cannot go negative, so
  the only site rule that can fire (`UNKNOWN_SITE_TYPE`) sits on `site_type`.
* **Marks are derived, never captured** — the same `householdMark` the web export prints.
  `Rx` needs the revisit outcome, which the card does not have; the card shows R/N and the
  summary line counts resolved.
* **REP-06 stays a tool** — for the next morning, when the tally has already been
  submitted. Same day, the revisit rides the tally under `revisits`.
* **The tool names did not change.** "House-to-House Tally" and "Revisit Tracking" are
  what the tiles still say: the worker asked for the tally to gain sections, not for a
  new tool, and the first section is still house to house.

## Phase 27 — Activity pictures on REP-05; readable amounts; capitalized names ✅

Backend phase 49 (2026-10-08). Asked for: *"add a section in activity report tool called
Activity pictures that will allow the user to take pictures that will form part of
his/her report … make number inputs in activity report to be comma formatted for easy
reading as one types. fields with explicit name convention i.e name, first_name, surname
should be auto formed to noun format."* The galleries and MOV pages the same request asked
for are web-only (backend phase 50) — the handset only captures.

| # | Task | Traces to |
|---|------|-----------|
| 27.1 ✅ | `ActivityPhotoQueue` (capture half, no `ApiClient`): pictures held in the vault against the draft id, kind `activity_photo` (never shown as a sheet), caption + position in `contextJson`, ≤20, budget-checked; remove/re-caption until sent; `purgeFor` | contract §7.18 |
| 27.2 ✅ | `AttendanceSheetUploader` pass three: a report's confirmed pictures handed in together to `POST /api/v1/activity-photos` with `report_client_uuid` = the draft id and the anchor read from the report's payload at hand-in time; **held back while the report is a draft or queued** (`_heldBack`, also in `dueCount`) | contract §7.18 |
| 27.3 ✅ | `CaptureAugmentation.extraSections` + `AugmentedSection`: a tool adds optional hub tiles after the document's sections (not counted in progress, never blocking Submit); REP-05 adds "Activity pictures" → `ActivityPicturesScreen` (camera / multi-pick gallery, 2-up grid, caption, remove, full-screen view, sent/waiting state) | M-REP-007 |
| 27.4 ✅ | `DraftRepository.cleanups`: a discarded or locally deleted record takes its pictures (rows and vault files) with it, after its own transaction commits | M-SYS-021 |
| 27.5 ✅ | `ThousandsSeparatorInputFormatter` (caret kept after the same digit) + `AppTextInput.number(grouped:)` + `FieldSpec.groupThousands` / `asGroupedByTool()`; REP-05 turns it on for every integer (amounts, GESI counts) — not global, so no year ever reads "2,026" | M-SYS-041 |
| 27.6 ✅ | `CapitalizeWordsInputFormatter` + `AppTextInput.textCapitalization`; applied to every text field whose id/property is `name`, `surname` or ends `_name(s)` (`first_name`, `full_name`, `head_name`, `org_name`, `vaccinator_names`, …) — enforced by the formatter, not left to the keyboard hint | M-SYS-041 |
| 27.7 ✅ | Tests: `input_formatters_test.dart`, `activity_photo_test.dart`; en + ha strings | — |

Notes:

* **Not a form answer, so no new form version.** The REP-05 document is unchanged and no
  corpus needs re-vendoring. The server links a picture to its report by the push
  record's `client_uuid` — which is the draft id the pictures were held against.
* **A correction re-sends its pictures under its own id** if the worker re-adds them;
  if not, the server prints the original version's set (lineage, backend phase 49).
* **Capitalization only ever upper-cases a word's first letter** — it never lower-cases,
  so `McDonald`, initials and a name typed in capitals stay as typed.

## Phase 28 — Pending communities in pickers; open what you sent; clear finished records ✅

Asked for (2026-10-12): *"mapped communities do not appear on other tools that need a list
of mapped communities until it has been reviewed and approved from the web … allow the list
be populated from the mapped list in the event of unsynced data from the web. Also for sent
data to the web, keep a list that will allow a user to view the data he sent. On the settings
allow the user to clear the saved data used for review to avoid the data from piling up. add a
feature to auto clear it also after a while."* No backend change: the server has accepted a
record naming an unapproved community since W-SYS-026 (sync contract §7.9); the app had not
caught up.

| # | Task | Traces to |
|---|------|-----------|
| 28.1 ✅ | Community picker (`ReferenceRepository.optionsFor('community')`) offers communities mapped here that are queued, sent or under review — by client_uuid, marked "(pending review)" — beside approved ones by server id; a community sent back for a fix is not offered | W-SYS-026, §7.9 |
| 28.2 ✅ | `PushService._heldForCommunity`: a record naming a local MOB-04 the server has not accepted (draft / queued / needs a fix) stays in the outbox unless that MOB-04 rides earlier in the same batch | §7.9 ordering |
| 28.3 ✅ | `CommunityRepository.repointDependents`, run by `CommunityMaterializer` when a fixed MOB-04 is queued: unsent records naming the rejected community move to the fix's id (column and payload) | W-SYS-026 |
| 28.4 ✅ | Sent records open read-only: `/sent/:id` → `SentRecordScreen` (status, date, community, reviewer's note, answers via `ReviewSummary` without Edit), against the record's **own** schema version; My Work's Sent cards are tappable (MON-02 keeps its report) | M-SYS-020 |
| 28.5 ✅ | `SentRecordPurger`: clears approved / superseded records nothing still needs (no outbox row, no tracker row or DIP day waiting, no unfinished capture naming or fixing it, not a picker-source tool, a MOB-04 only once its community has a server id, every photo delivered) — rows, media rows and files | M-DATA-005 |
| 28.6 ✅ | Settings → Storage → Sent records: count, "Clear approved records" behind a confirmation, "Clear approved records after" 7 / 30 (default) / 90 days / Never (`sent_retention_days`, SharedPreferences) | — |
| 28.7 ✅ | Auto-clear after each foreground sync's pull and in the hourly background task; at most daily (`sync_last_sent_purge_at`), never fails a run | — |
| 28.8 ✅ | Tests: `push_dependency_hold_test`, `reference_options_pending_community_test`, `sent_record_purger_test`, `sent_records_test` (widgets); en + ha strings | — |

Notes:

* **Already-sent dependents of a rejected community cannot be re-pointed** from the phone;
  the server leaves them unlinked until someone links them on the web. The picker hides a
  rejected community so new captures do not add to that.
* **Picker-source tools are never cleared** (MOB-09, MOB-10, MOB-11, REP-07, MON-04): their
  captures are offered as answers in later captures, and clearing one would empty that picker.
* **Under-review records are never cleared**: `_applyOutcome` drops an outcome whose row is
  gone, so a later rejection would never reach the worker.
* No schema change: the retention lives in SharedPreferences (readable by the background
  isolate, kept across sign-out) and the throttle in KvStore.

## Phase 29 — Discipline on the screening (MOB-02 v3) ✅

Asked for (2026-10-14): *"Add discipline to screening tool for both the mobile and web, also
let the discipline come from reference data, populate it with common disciplines, like
engineering, mathematics, biology, physics, MBBS, pharmacy etc."* Server half is backend
phase 55: `mob02_screening` **v3** adds an optional `discipline`, a `select_one` dropdown in
the qualification step bound to the new admin-editable `disciplines` option list (30 seeded:
Engineering, Mathematics, Statistics, Physics, Chemistry, Biology, … MBBS, Pharmacy, Nursing,
Public Health, … Other).

| # | Task | Traces to |
|---|------|-----------|
| 29.1 | Re-vendored: rendering corpus 27 → 28 (`mob02_screening.v3.json`), schema seed, option seed with `_meta.version` `2.0-screening-discipline` (66 lists) | W-MOB02-050 |
| 29.2 | Tests: `screening_rules_test.dart` group "v3 asks for the discipline" (binding, optional, seed carries the list) | — |

No renderer change: `select_one` + `dropdown` over an option list is already rendered (MOB-04
v2's road access). A handset still holding v2 keeps filing v2 records; it adopts v3 on its
next schema pull.

## Phase 13 — MOB-08 Add Planned Activity ✅

The Action Plan is a **web-owned grid** and stays one. What was missing was the case
the tool exists to serve: a field worker standing in the community sees work nobody
planned and has nowhere to put it. Phase 13 gives them one activity, not the grid.

**13.1 — the tile.** `ToolDef(code: 'MOB-08', schemaCode: 'mob08_activity', phase: 13,
projectScoped: true)` plus two ARB keys, and `test/widgets/mob08_slice_test.dart`
driving the real router against the production document from the corpus.

That is the whole change set. **No drift table, no repository, no screen, no
migration, no second push channel** — and that is the finding worth carrying, not an
accident of scope. Because the backend routes the activity through the ordinary
review gate, it is an ordinary capture: one `submissions` row, one `outbox_entries`
row, and `PushService` sends the same envelope it sends for everything else. The
app's central property — *a new capture tool is a published document, not a code
change* (P-ADR-004) — held on the first tool added since Phase 10.

Contrast Phase 9's MON-01 row deltas, which needed a mirror table with a
`pendingDeltaJson` column, a reconcile-on-read repository and a hand-built screen —
all of it because a delta **bypasses** review and edits a live server-owned row. The
review gate is what buys the cheapness here. Any future tool that wants to *edit*
server state rather than *propose* it should expect MON-01's bill, not this one.

What the worker sees afterwards is the ordinary outcome path: the record sits in My
Work as Waiting, a rejection arrives on the inbox stream and surfaces as
needs-attention with the supervisor's reason. Two things they cannot see from the
handset, and the field copy says so rather than leaving them guessing (M-MOB08-030):
the activity does not appear in the MON-01 tracker until a manager runs "Sync from
action plan", and if the community's plan was never finalized it waits for that too.

Corpus re-vendored with `bash tool/sync_rendering_corpus.sh` — 16 documents now.
`status` binds the shared `plan_activity_status` list rather than carrying its own
labels, so the handset and the web grid cannot disagree about the codes; the
conformance suite's "every option_list a document binds is in the shipped seed" check
is what would have caught it if they could.

Backend half: `docs/plan/phase-29-action-plan-field-capture.md` in the platform repo.

## Phase 13.2 — Reference data is the validation truth ✅

A backend change with two small mobile consequences, both worth knowing about.

**What changed on the server**: a published document no longer pins an `enum` on any
field bound to an option list. The list owns those codes, and the server checks
against the live one (rendering contract §5.1). This closed a reported bug where an
option an admin added never appeared on a form.

**13.2a — the renderer needed no change, and that is the finding.**
`OptionCatalog.choicesFor` gates choices on `field.enumCodes`; with nothing pinned,
`pinned.isEmpty` shows every active item and the loop that used to *re-append* retired
codes has nothing to append. So the fix arrived by deletion. `enumCodes` has exactly
one consumer in `lib/` — that gate — so there was nothing else to check.

**13.2b — `seed_loader` now reads `active`.** The shared seed carries nine retired
legacy code spellings (`sms` for `sms_text_messages`, and so on) so rows that already
store them resolve a label. The loader ignored the flag, which would have made them
*selectable* on a fresh handset, offline, until its first reference pull — the exact
opposite of the intent. `assets/seed/commr_option_lists_seed.json` re-synced and
`_meta.version` bumped to `1.5-refdata-is-validation-truth`, without which
`ensureSeeded()` no-ops on every existing install.

**The conformance guard was replaced, not just updated.** It used to assert that a
bound field's enum and its list named the same codes, by iterating `field.enumCodes`.
Removing the enums made that loop iterate zero times — so it passed while testing
nothing. It now asserts the invariant directly: a bound field pins no enum. Worth
remembering as a shape: a test that loops over something optional goes quiet rather
than red when the something disappears.

Backend half: `docs/plan/phase-30-reference-data-propagation.md`.

## Deferred by design (do not accidentally build)

iOS client · CRDT/collaborative sync · in-app report authoring (web-only) · attendance-photo transcription review (web-side Tier B) · multi-tenant anything · analytics/telemetry SDKs.

**Shorebird code push (task 12.6) — declined 2026-08-04, Phase 12, at Salim's
direction.** Not "off by default": not integrated at all. It is a paid hosted
service that the app would phone home to for patches, which is the same objection
this project raises to Firebase and Sentry, arriving as a build feature instead of
a dependency — and it does not fit the distribution model, where every
organization builds and signs its own APK against its own instance (P-ADR-002),
so there is no single artifact for a patch stream to target.

The upgrade prompt the task pairs with it **already existed and is better than a
version check**: a document the build cannot render produces *"This form needs a
newer app — ask your supervisor to update SMART CoMM-R"* (`unsupportedFormTitle`),
driven by what the server publishes rather than by a number someone has to keep
accurate. Settings → About shows the version a supervisor reads out. The backend
has no `min_app_version` endpoint and now needs none.

**Voice notes on long-text fields (M-SYS-041, task 11.4 [S]) — dropped
2026-08-03, Phase 11, at Salim's direction, with a hand-over guide rather than a
one-line deferral: `docs/FUTURE_VOICE_NOTES.md`.** Three gates stand in front of
it and none is mobile's to open alone: (1) the server **rejects audio outright** —
`MediaKind` is `image`/`document`/`other` and no audio MIME is allowed on any of
them, so a recorded note cannot leave the handset; (2) **a sync record has no
media key**, so a form *answer* cannot carry a media id at all (§7.7) — MON-04's
photograph works around this by not being an answer, and the hard part is not the
plumbing but the ordering, since the form must never wait for the media (Phase 5);
(3) **no published document uses `voice_note`**, so there would be nothing to
render and nothing real to test against.

What already exists is recorded in the guide, because it is more than expected:
the widget is in the rendering contract, mobile parses it *and* its `max_seconds`
cap, `MediaVault` needs no change, and the wipe already covers it. `RECORD_AUDIO`
was removed from the manifest with this decision — a microphone permission a
worker can read, with no feature behind it. **The same three gates apply to
`photo` and `signature` as form fields**, and `signature` never had a plan task at
all.

**Share-as-image for the problem tree (M-MOB11-020 [S]) — dropped 2026-07-31,
Phase 8, at Salim's direction.** Not deferred: the web already renders and
exports the tree, and it would have been this app's first deliberate outward
data path, in a build that runs FLAG_SECURE over an encrypted store. The tree
visual itself ships (`ProblemTreeScreen`).
