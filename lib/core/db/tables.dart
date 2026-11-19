import 'package:drift/drift.dart';

/// Local schema per SRD-M §5.1 — SQLCipher-encrypted SQLite.
///
/// Reference tables are server-authoritative read-only mirrors delivered by
/// the reference sync stream; capture tables are device-owned until synced.
/// JSON payloads ride TEXT columns bound to a form-schema version, mirroring
/// the server's JSONB-on-a-relational-spine model (SAD §10.2).

// ---------------------------------------------------------------------------
// Reference data (ref_* — read-only mirrors, M-SYS-011)
// ---------------------------------------------------------------------------

class RefStates extends Table {
  /// Server entity id (UUID). Reference answers store **ids**, not codes —
  /// the rendering contract's `reference` widget is "string (entity id)" and
  /// the backend materializer reads `payload['state']` as a foreign key.
  /// Null only until the first reference sync fills it.
  TextColumn get id => text().nullable()();
  TextColumn get code => text()();
  TextColumn get name => text()();
  TextColumn get nameHa => text().nullable()();

  @override
  Set<Column> get primaryKey => {code};
}

class RefLgas extends Table {
  /// Server entity id (UUID) — see [RefStates.id].
  TextColumn get id => text().nullable()();
  TextColumn get code => text()();
  TextColumn get stateCode => text()();
  TextColumn get name => text()();
  TextColumn get nameHa => text().nullable()();

  @override
  Set<Column> get primaryKey => {code};
}

class RefWards extends Table {
  /// Server entity id (UUID) — see [RefStates.id].
  TextColumn get id => text().nullable()();
  TextColumn get code => text()();
  TextColumn get lgaCode => text()();
  TextColumn get name => text()();
  TextColumn get nameHa => text().nullable()();

  @override
  Set<Column> get primaryKey => {code};
}

class RefSettlements extends Table {
  /// Server entity id (UUID) — see [RefStates.id]. Stays null for a
  /// settlement added in the field: it has no server identity yet, so a
  /// capture referencing it travels by name until the server reconciles it.
  TextColumn get id => text().nullable()();
  TextColumn get code => text()();
  TextColumn get wardCode => text()();
  TextColumn get name => text()();
  TextColumn get nameHa => text().nullable()();

  /// Settlements may be free-added in the field (MOB-02 §B, MOB-04);
  /// local additions sync up and are reconciled server-side.
  BoolColumn get isLocalAddition =>
      boolean().withDefault(const Constant(false))();

  @override
  Set<Column> get primaryKey => {code};
}

/// Projects the user is assigned to (reference stream mirror, M-SYS-010).
/// The active project id lives in [KvStore]; every capture stamps it.
class RefProjects extends Table {
  TextColumn get id => text()();
  TextColumn get name => text()();

  /// Not archived server-side.
  BoolColumn get active => boolean().withDefault(const Constant(true))();

  /// This user may capture into and push to this project
  /// (`identity.ProjectAssignment`, contract §7.8).
  ///
  /// Deliberately **not** merged with [active]: they answer different
  /// questions, and one column cannot tell an archived-but-assigned project
  /// from a revoked one — which is the difference between "this work is
  /// finished" and "you were removed from this team".
  ///
  /// Defaults **true**, and that is load-bearing. A device upgrading to this
  /// schema has never been told its assignments, so every project must stay
  /// visible until the first reference pull says otherwise. Defaulting false
  /// would blank a handset the moment it upgraded and leave it blank until it
  /// found signal. See [SyncKeys.assignedProjectsSource] for how "we have
  /// never been told" is distinguished from "told, and it is empty".
  BoolColumn get assigned => boolean().withDefault(const Constant(true))();

  @override
  Set<Column> get primaryKey => {id};
}

/// Fixed option lists (seeded from assets/seed/commr_option_lists_seed.json,
/// then updated by the reference stream). Bilingual labels per M-SYS-040;
/// `labelHa` falls back to `labelEn` when null.
class OptionItems extends Table {
  TextColumn get listCode => text()();
  TextColumn get optionCode => text()();
  TextColumn get labelEn => text()();
  TextColumn get labelHa => text().nullable()();
  IntColumn get sortOrder => integer().withDefault(const Constant(0))();
  BoolColumn get allowsOtherText =>
      boolean().withDefault(const Constant(false))();
  BoolColumn get active => boolean().withDefault(const Constant(true))();

  @override
  Set<Column> get primaryKey => {listCode, optionCode};
}

/// Versioned scoring weight-sets for MOB-09 §H on-device scoring.
/// The version used is stamped on every assessment submission
/// (M-MOB09-020; parity with backend golden fixtures, AC-M-MOB09-A).
class ScoringWeights extends Table {
  IntColumn get version => integer()();
  TextColumn get weightsJson => text()();
  DateTimeColumn get receivedAt => dateTime()();

  @override
  Set<Column> get primaryKey => {version};
}

/// Published form-schema versions from the schemas stream (SAD §7.2).
/// A submission binds permanently to its capture version (P-QA-5).
class FormSchemas extends Table {
  TextColumn get code => text()();
  IntColumn get version => integer()();
  TextColumn get schemaJson => text()();
  DateTimeColumn get receivedAt => dateTime()();

  @override
  Set<Column> get primaryKey => {code, version};
}

// ---------------------------------------------------------------------------
// Capture & work state (device-owned)
// ---------------------------------------------------------------------------

/// Local mirror of the project's communities: approved communities from the
/// reference stream plus the user's own unsynced captures (M-MOB04-020).
class Communities extends Table {
  /// client_uuid (UUIDv7) for own captures; server id-keyed rows keep it too.
  TextColumn get id => text()();
  TextColumn get serverId => text().nullable()();
  TextColumn get projectId => text()();

  /// Geo **entity ids**, exactly as the capture's payload carries them — the
  /// same references the server resolves into foreign keys. Named `ref`, not
  /// `code`, because that is what they are.
  TextColumn get stateRef => text().nullable()();
  TextColumn get lgaRef => text().nullable()();
  TextColumn get wardRef => text().nullable()();

  TextColumn get settlementName => text()();

  /// Denormalized for the communities list, which must render offline
  /// without parsing every payload (M-MOB04-020).
  IntColumn get estimatedPopulation => integer().nullable()();
  TextColumn get accessibilityStatus => text().nullable()();

  /// The worker was warned this looked like an existing community and chose
  /// to continue; a supervisor resolves it on review (M-MOB04-030).
  BoolColumn get flaggedDuplicate =>
      boolean().withDefault(const Constant(false))();

  TextColumn get payloadJson => text()();
  TextColumn get syncState => text()();
  DateTimeColumn get capturedAt => dateTime()();

  @override
  Set<Column> get primaryKey => {id};
}

/// Local mirror of a community's stakeholders (M-MOB05-040).
///
/// Built the same way [Communities] is — the device's own MOB-05 capture is
/// promoted here the moment it is queued, keyed on the submission's
/// client_uuid — with one difference: sync-contract v1 has **no stakeholder
/// stream**, so every row is one this device captured. A stakeholder mapped
/// by a colleague is not visible here until the contract grows a channel for
/// it (BUILD_PLAN Phase 6 notes).
///
/// [quadrant] is derived on write rather than read: the list filters on it,
/// and a filter that re-derives per row would be re-implementing a server
/// rule in a second place.
///
/// There is deliberately **no `syncState` column**. [Communities] has one and
/// nothing ever updates it, so a community captured on this device shows
/// "Waiting" for the rest of the install's life; Phase 5 spent a day on the
/// same class of bug in My Work. A stakeholder's state is the state of the
/// submission it came from, so the list reads it by joining [Submissions] on
/// [id] and there is no second copy to fall behind.
class Stakeholders extends Table {
  /// client_uuid of the submission that captured this stakeholder.
  TextColumn get id => text()();
  TextColumn get serverId => text().nullable()();

  /// The community answer, as the payload carries it — a server community id,
  /// or the client_uuid of one mapped on this device and not yet pushed.
  TextColumn get communityId => text()();
  TextColumn get projectId => text().nullable()();

  /// Denormalized for the list, which must render offline without decoding
  /// every payload.
  TextColumn get name => text()();
  TextColumn get roleLabel => text().nullable()();
  TextColumn get influenceLevel => text()();
  TextColumn get interestLevel => text()();
  TextColumn get quadrant => text()();

  TextColumn get payloadJson => text()();
  DateTimeColumn get capturedAt => dateTime()();

  @override
  Set<Column> get primaryKey => {id};
}

/// Every capture, every state (SRD §5.1 submissions). The state column holds
/// SubmissionState.name; the state machine is authoritative on device
/// (FRD-M §6.1) and survives kill/reboot (AC-M-SYS-020-A).
class Submissions extends Table {
  /// client_uuid — UUIDv7 minted at creation (SAD §7.1).
  TextColumn get id => text()();
  TextColumn get toolCode => text()();
  IntColumn get formVersion => integer()();
  TextColumn get communityId => text().nullable()();
  TextColumn get projectId => text().nullable()();
  TextColumn get payloadJson => text()();
  TextColumn get state => text()();
  TextColumn get serverId => text().nullable()();

  /// Display time from the untrusted device clock; ordering uses [seq].
  DateTimeColumn get capturedAt => dateTime()();

  /// Monotonic per-device sequence — the trusted ordering signal.
  IntColumn get seq => integer()();

  RealColumn get geoLat => real().nullable()();
  RealColumn get geoLng => real().nullable()();
  RealColumn get geoAccuracyM => real().nullable()();

  /// Set when GPS was unavailable or accuracy > threshold: capture is
  /// flagged, never blocked (SAD §9.5).
  BoolColumn get geoDegraded => boolean().withDefault(const Constant(false))();

  TextColumn get createdBy => text().nullable()();

  /// Fix-and-resubmit chains: id of the rejected submission this replaces.
  TextColumn get linkedTo => text().nullable()();

  /// Plain-language server reason when state = needsAttention / rejected.
  /// Written by a human reviewer (or the ingest validator) — shown to the
  /// worker as the supervisor's note, never as the app's own copy.
  TextColumn get attentionReason => text().nullable()();

  /// The server's `reason_code`. Free text server-side (a reviewer picks it),
  /// so the device treats it as a diagnostic detail, not a translation key —
  /// the localized headline comes from [state] (M-SYS-020 plain language).
  TextColumn get attentionCode => text().nullable()();

  /// Field-level `errors[]` from a push rejection, verbatim JSON. Shown only
  /// under "details"; the worker sees plain language first.
  TextColumn get attentionDetailJson => text().nullable()();

  DateTimeColumn get updatedAt => dateTime()();

  @override
  Set<Column> get primaryKey => {id};
}

/// Append-only outbox (SAD §6.3): what still has to reach the server.
class OutboxEntries extends Table {
  TextColumn get submissionId => text()();

  /// Assigned when the push batch is formed; Idempotency-Key =
  /// device_id + batchNo (M-DATA-001).
  ///
  /// Written **before** the request goes out and cleared only when results
  /// are applied. A row still carrying a batchNo on the next run is an
  /// in-flight batch whose fate is unknown — it is retransmitted under the
  /// same key, and the server replays its original response byte-for-byte
  /// (P-QA-2). That is what makes a kill mid-push incapable of duplicating.
  IntColumn get batchNo => integer().nullable()();
  IntColumn get attemptCount => integer().withDefault(const Constant(0))();
  TextColumn get lastError => text().nullable()();
  DateTimeColumn get queuedAt => dateTime()();

  /// Backoff gate: the row is invisible to batch forming until this passes.
  /// Null means "eligible now". Durable, so backoff survives a restart
  /// instead of a relaunch becoming a free retry.
  DateTimeColumn get nextAttemptAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {submissionId};
}

/// Content-addressed media the device holds (M-SYS-031). First written in
/// Phase 9 by MON-04's paper path; Phase 11 adds the storage budget and
/// pruning.
///
/// **Resumable chunked upload is NOT coming, and the requirement was re-scoped
/// rather than deferred** (2026-08-03, Salim's call). S3-compatible storage
/// requires every multipart part but the last to be ≥5 MiB — measured on this
/// stack's MinIO, where 4 MiB is rejected `EntityTooSmall` — so a ~200 KB
/// photographed sheet is a *single* part and multipart buys no resumability at
/// all at the sizes this app moves. The resilience that matters is the bounded
/// retry with a **fresh** signed URL per attempt, which is what a 15-minute TTL
/// demands, and that already ships. See D18 in docs/BACKEND_SCORING_FIXES.md.
///
/// [sha256] is the primary key, so photographing the same sheet twice is one
/// row and one upload. The upload is a **four-step** flow against the server
/// (contract §7.7) and each step's result is recorded, because none of it is
/// idempotent by content: [serverMediaId] arrives from `POST /media/uploads`,
/// and [parkedRecordId] from `POST /api/v1/attendance-sheets`. Retrying a
/// step whose id is already stored would create a second parked sheet, so the
/// ids *are* the state machine.
class MediaIndexEntries extends Table {
  TextColumn get sha256 => text()();
  TextColumn get path => text()();
  TextColumn get kind => text()(); // photo | voice_note | signature
  TextColumn get submissionId => text().nullable()();
  TextColumn get uploadState => text()(); // pending | uploading | uploaded | confirmed | parked | attention
  IntColumn get bytes => integer()();
  DateTimeColumn get createdAt => dateTime()();

  /// media_svc's id for the object, from step 1. Present once requested, and
  /// reused on every retry of steps 2–3 rather than asking for a second one.
  TextColumn get serverMediaId => text().nullable()();

  /// The server record the media was filed against in step 4 — for MON-04 the
  /// `AttendanceExtract` id. Its presence is what makes the row done.
  TextColumn get parkedRecordId => text().nullable()();

  /// The header the device captured and step 4 must send (activity title,
  /// location, dates, community, project). Held here because the photo is not
  /// a form answer and rides no submission payload (contract §7.7).
  TextColumn get contextJson => text().nullable()();

  /// Durable retry state, the same shape [OutboxEntries] uses — a field link
  /// drops uploads, and a presigned URL expires in 15 minutes, so a bounded
  /// backoff is the difference between "will retry" and "spins".
  IntColumn get attemptCount => integer().withDefault(const Constant(0))();
  TextColumn get lastError => text().nullable()();
  DateTimeColumn get nextAttemptAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {sha256};
}

/// Read-only cache of approved DIP day plans in the device-user's scope
/// (M-MOB13-010); REP-06/07 captures link to these days (Phase 10).
///
/// Delivered by the **inbox** stream's `dip_schedule` (contract §7.5) — not
/// the reference stream, whatever M-MOB13-010 used to say. One row per *day*,
/// though the server sends one item per *plan*, because the day is what a
/// worker looks at and what a tally references.
class DipDays extends Table {
  TextColumn get id => text()();

  /// `team_code` off the plan. There is no Team model on the server: a
  /// device's "team" is its user's geo/project scope, and this is a label to
  /// show, never something to filter on.
  TextColumn get teamId => text()();
  DateTimeColumn get dayDate => dateTime()();
  TextColumn get settlement => text()();
  TextColumn get transport => text().nullable()();
  TextColumn get landmarksJson => text().nullable()();
  TextColumn get meetingPoint => text().nullable()();
  TextColumn get targetsJson => text().nullable()();
  IntColumn get revision => integer().withDefault(const Constant(0))();

  /// The owning `DIPlan` id — days group under their plan, and the round is a
  /// plan-level fact.
  TextColumn get planId => text().nullable()();
  TextColumn get projectId => text().nullable()();

  /// Contract §7.5 splits what the paper micro-plan keeps in one cell. Two
  /// fields, both free text on the server ("3 km", "45 minutes"), and both
  /// rendered — a device that joined them would be inventing a format.
  TextColumn get distanceFromMeetingPoint => text().nullable()();
  TextColumn get estimatedTravelTime => text().nullable()();

  /// The day as delivered, plus the plan context it needs. Kept whole for the
  /// same reason `Communities.payloadJson` is: the columns above are what the
  /// list reads without decoding JSON per row, and this is everything else,
  /// so a server that starts sending a new key loses nothing before the app
  /// learns to show it. Phase 10's tally prefill reads it.
  TextColumn get payloadJson => text().nullable()();

  /// An outcome the worker recorded and the server has not yet applied
  /// (M-MOB13-030). The recorded outcome itself lives in [payloadJson] under
  /// `outcome`, exactly as the server sends it; only the unsent edit needs
  /// columns, and only so a pull cannot wipe it — `PullService._applySchedule`
  /// carries both across every upsert, as `_applyTrackerRows` does for a row.
  TextColumn get pendingOutcomeJson => text().nullable()();
  TextColumn get pendingSubmissionId => text().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

/// DIP plan **headers** in the device-user's scope, every status — the pick list
/// for the MOB-13 day plan (M-MOB13-020, sync contract §7.15).
///
/// Delivered by the inbox stream's `dip_plans` key, a different key from
/// `dip_schedule` on purpose: that one is approved plans *with their days* and
/// feeds My Schedule; this one is a round, a place and a team code, nothing a
/// worker could act on, and it has to be visible before approval because the
/// days the team files here are what makes the plan approvable. Nothing here is
/// ever shown as a schedule.
///
/// Upsert-only, like [DipDays]: the inbox is a delta and never sends a
/// tombstone. A header deleted on the web stays cached until a push against it
/// is refused (`DIP_NOT_FOUND`), which is the contract's signal.
class DipPlans extends Table {
  TextColumn get id => text()();
  TextColumn get projectId => text().nullable()();

  /// `ipd` / `sipd` / `mop_up` — the server's `DIPRoundType` codes.
  TextColumn get roundType => text()();
  IntColumn get year => integer()();
  TextColumn get teamCode => text().withDefault(const Constant(''))();
  TextColumn get settlementHead => text().withDefault(const Constant(''))();

  /// `draft` / `submitted` / `approved`. Shown beside the label so a worker
  /// filing against a draft knows the supervisor has not signed it yet.
  TextColumn get status => text()();

  /// Names, not ids — scope was applied server-side and the device never
  /// filters a header by geo (§7.15).
  TextColumn get stateName => text().withDefault(const Constant(''))();
  TextColumn get lgaName => text().withDefault(const Constant(''))();
  TextColumn get wardName => text().withDefault(const Constant(''))();
  IntColumn get dayCount => integer().withDefault(const Constant(0))();
  DateTimeColumn get updatedAt => dateTime().nullable()();

  /// The header as delivered, so a key the server starts sending is kept
  /// before the app learns to show it.
  TextColumn get payloadJson => text().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

/// Living-tracker rows mirrored for every community in scope — MON-01's and, since
/// phase 18, MON-03's. Offline edits are row-scoped deltas in [pendingDeltaJson];
/// stale rowVersion on push → needs_attention re-apply flow (M-MON01-030).
///
/// Not one-shot captures: a tracker row is a *living* document the device
/// edits repeatedly, which is why the row is mirrored here rather than being
/// reconstructed from submissions.
///
/// **Two kinds in one table, discriminated by [trackerKind].** One table because
/// everything about a row except its columns is identical — the base/delta split, the
/// reconcile-on-read, the stale re-apply, the project stamping — and a second table
/// would have duplicated all of it to change a column list. What that costs is
/// vigilance: every read here must filter on the kind, or one tracker's activities
/// surface in the other's list. `TrackerRowRepository` is the only reader, and it
/// takes the kind in its constructor for that reason.
class TrackerRows extends Table {
  TextColumn get rowId => text()();
  TextColumn get communityId => text()();

  /// `implementation` (MON-01) or `transition` (MON-03) — `TrackerKind` server-side.
  ///
  /// Defaulted rather than nullable, and defaulted to `implementation`: every row
  /// that existed before this column did was MON-01's, so the default is the truth
  /// about them and no backfill is needed.
  TextColumn get trackerKind =>
      text().withDefault(const Constant('implementation'))();
  IntColumn get rowVersion => integer()();
  TextColumn get fieldsJson => text()();
  TextColumn get pendingDeltaJson => text().nullable()();
  DateTimeColumn get updatedAt => dateTime()();

  /// The owning tracker's id — an `ImplementationTracker` or a `TransitionTracker`
  /// depending on [trackerKind]. The delta payload requires it
  /// (`{tracker, row_id, row_version, changes}`) and no other table carries
  /// it, so a row without this cannot be saved at all.
  TextColumn get trackerId => text().nullable()();

  /// The `submissions` row carrying the queued delta, so the list can show a
  /// row's sync state by joining rather than duplicating it — the lesson from
  /// `Communities.setSyncState`, which exists and is never called, leaving a
  /// captured community reading "Waiting" for the life of the install.
  TextColumn get pendingSubmissionId => text().nullable()();

  /// The owning project, resolved from [communityId] at apply time.
  ///
  /// The inbox does not carry it, so it is looked up against the `communities`
  /// mirror and left **null when the community is not there** — which happens
  /// routinely and innocently: the background path pulls the inbox without
  /// pulling communities, and `pullCommunities` swallows a per-project failure
  /// with `continue`.
  ///
  /// Null therefore means *unresolved*, not *unassigned*, and every reader
  /// treats it as visible. Resolving once and storing it — rather than joining
  /// on each read — is what stops a row flickering in and out of the Implementation Plan
  /// as the mirror fills in.
  TextColumn get projectId => text().nullable()();

  @override
  Set<Column> get primaryKey => {rowId};
}

/// Per-stream delta cursors (schemas / reference / inbox — M-DATA-002).
/// Cursors advance atomically with the data they describe (FR-M-020).
class SyncCursors extends Table {
  TextColumn get stream => text()();
  TextColumn get cursor => text()();
  DateTimeColumn get updatedAt => dateTime()();

  @override
  Set<Column> get primaryKey => {stream};
}

/// Field diagnostics ring buffer (M-NFR-005, BUILD_PLAN 5.9).
///
/// Telemetry SDKs are banned outright, so the only way a supervisor can find
/// out why a handset stopped syncing is a log the worker can hand over. Rows
/// are **PII-free by construction**: [event] is a fixed code from
/// `DiagEvent`, and [detailJson] carries counts, durations, HTTP statuses and
/// error codes only — never payloads, names, coordinates or tokens. Oldest
/// rows are pruned past a fixed cap so the buffer cannot grow unbounded.
/// One row is one `DiagEntry`; its [event] is a `DiagEvent` code.
class DiagEntries extends Table {
  IntColumn get id => integer().autoIncrement()();
  DateTimeColumn get at => dateTime()();

  /// `info` | `warn` | `error` — drives the icon in Settings, nothing else.
  TextColumn get level => text()();

  /// Fixed event code (e.g. `push_batch_sent`), never a formatted sentence.
  TextColumn get event => text()();

  /// Small PII-free JSON object; null when the code says everything.
  TextColumn get detailJson => text().nullable()();
}

/// Small durable key-values: active project id, device id, seq counter,
/// storage-budget bookkeeping.
class KvStore extends Table {
  TextColumn get k => text()();
  TextColumn get v => text()();

  @override
  Set<Column> get primaryKey => {k};
}

/// The deploying organisation's own MOB-03 profile, mirrored for offline read
/// (M-MOB03-010).
///
/// **One row, always.** [id] is a fixed sentinel rather than a server id, because
/// the server side is a singleton too (`Organization.singleton=1`) — there is
/// exactly one deploying organisation per instance, and a table that could hold
/// two would invite code that has to choose between them.
///
/// **This is NOT reference-stream data, whatever M-MOB03-010 says.** That
/// requirement reads "refreshed via reference stream" and the reference stream's
/// `organization` key is `ExternalOrganization` — the *partner* organisations
/// operating in a community, which MOB-04's community detail already renders. The
/// deploying org's own record is on no stream at all: it is
/// `GET /api/v1/organization/profile`, pulled into this mirror the same way
/// project communities are (contract note, D17 in docs/BACKEND_SCORING_FIXES.md).
/// Same class of error as D15, which said My Schedule came from the reference
/// stream when it comes from the inbox.
///
/// Nothing here is ever captured or pushed. The whole table is a read cache, so a
/// pull may replace it wholesale and a wipe simply deletes it.
class OrgProfile extends Table {
  /// Always [kOrgProfileSingleton]. See the class note.
  TextColumn get id => text()();

  TextColumn get orgName => text()();

  /// media_svc's id for the logo. Kept even when the bytes are not, because it is
  /// what says "there is a logo" versus "this org has never uploaded one".
  TextColumn get logoMediaId => text().nullable()();

  /// Vault path of the cached logo, once fetched.
  ///
  /// Separate from [logoMediaId] because the two go missing independently: the id
  /// arrives on every pull, the bytes only if the fetch succeeded while the
  /// presigned url was still alive (≤15 minutes — D14's shape).
  TextColumn get logoPath => text().nullable()();

  /// The 18 elements' content, verbatim from the server's `profile` object.
  TextColumn get profileJson => text()();

  /// The server's **computed** compliance block — `supplied`, `total`, `percent`
  /// and one entry per element. Stored as sent rather than recomputed: the
  /// percentage a worker sees must be the one the office sees, and the element
  /// list is the server's enum order, which drives the checklist layout.
  TextColumn get complianceJson => text()();

  DateTimeColumn get fetchedAt => dateTime()();

  @override
  Set<Column> get primaryKey => {id};
}

/// The only id [OrgProfile] ever holds.
const kOrgProfileSingleton = 'singleton';
