/// Durable sync bookkeeping in [KvStore] — one place, so nothing invents a
/// key string at a call site.
///
/// All of it lives inside the encrypted database on purpose: the batch counter
/// in particular must survive kill and reboot, because reusing a batch number
/// after a crash would ask the server to replay the *wrong* cached response.
abstract final class SyncKeys {
  /// Monotonic batch number. Paired with `device_id` it is the idempotency
  /// key the server dedupes on for 7 days (sync-contract §2).
  static const batchCounter = 'sync_batch_counter';

  /// Server clock skew seen on the last push, in seconds — surfaced in
  /// diagnostics, never used to correct a timestamp (device clocks stay
  /// untrusted; ordering is by seq).
  static const lastClockSkewSeconds = 'sync_last_clock_skew_seconds';

  /// Last completed push/pull wall-clock times, for the banner's freshness
  /// line ("Sent 20 minutes ago").
  static const lastPushAt = 'sync_last_push_at';
  static const lastPullAt = 'sync_last_pull_at';

  /// Counts from the most recent run, for the banner.
  static const lastPushedCount = 'sync_last_pushed_count';
  static const lastPulledCount = 'sync_last_pulled_count';

  /// Set the moment a wipe instruction is seen and cleared only when the wipe
  /// has finished. A device killed mid-wipe reads this on next boot and
  /// finishes the job (M-SYS-003).
  static const wipePending = 'sync_wipe_pending';

  /// When finished sent records were last auto-cleared — so the clear runs at
  /// most once a day, not on every sync (mobile Phase 28).
  static const lastSentPurgeAt = 'sync_last_sent_purge_at';

  /// A diagnostics bundle the worker asked to send that has not been
  /// delivered yet (BUILD_PLAN 5.9).
  static const diagnosticsPending = 'diagnostics_pending';

  /// Where `ref_projects.assigned` last came from: `'reference'` once the
  /// server has sent a `projects` key on `/sync/reference`, absent until then.
  ///
  /// This key is the whole difference between *"we have never been told which
  /// projects this user holds"* and *"we were told, and the answer is none"* —
  /// which look identical in the database (`assigned` true everywhere vs
  /// false everywhere is not the distinction; a brand-new device has no rows
  /// at all). Inferring it from a row count instead would mean that the first
  /// pull against an older backend, which sends no `projects` key, reads as
  /// "assigned to nothing" and empties every handset in the fleet.
  ///
  /// Durable rather than in-memory because three separate call sites need the
  /// answer — the first-run gate, the sync engine, and the background isolate,
  /// which builds its own [PullService] and shares no state with the others.
  static const assignedProjectsSource = 'assigned_projects_source';

  /// When that set was last confirmed, ISO-8601. `ref_projects` has no
  /// `updatedAt`, so without this there is no way to answer "when did this
  /// device last hear about assignments" — the first question anyone asks when
  /// a supervisor disputes what a handset is showing.
  static const assignedProjectsSyncedAt = 'assigned_projects_synced_at';
}

/// The cursored pull streams (sync-contract §3, §7.19). Values are the stream
/// path segment *and* the `sync_cursors.stream` primary key.
enum PullStream {
  schemas,
  reference,

  /// Settlements, paged on their own cursor (contract §7.19). They used to ride
  /// inside `reference`, which stopped being possible once the eHA master list
  /// put ~300k of them on the server: one snapshot was 78 MB and four minutes.
  settlements,
  inbox;

  String get path => '/api/v1/sync/$name';
}
