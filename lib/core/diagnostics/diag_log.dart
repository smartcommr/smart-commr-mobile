import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart';

import '../db/app_database.dart';

/// Fixed event codes for the field diagnostics buffer (BUILD_PLAN 5.9).
///
/// Codes, never sentences: the buffer is read by a supervisor who may be
/// looking at a Hausa handset, and a code can be explained once instead of
/// translated forever.
abstract final class DiagEvent {
  static const syncRunStarted = 'sync_run_started';
  static const syncRunFinished = 'sync_run_finished';
  static const syncRunFailed = 'sync_run_failed';
  static const syncSkippedOffline = 'sync_skipped_offline';

  static const pushBatchSent = 'push_batch_sent';
  static const pushBatchApplied = 'push_batch_applied';
  static const pushBatchFailed = 'push_batch_failed';
  static const pushBatchReplayed = 'push_batch_replayed';
  static const pushRecordRejected = 'push_record_rejected';

  /// The server refused a campaign record for a cross-check the device also
  /// implements and did not raise — the two sides have drifted (10.8).
  static const crossCheckDivergence = 'crosscheck_divergence';
  static const pushRecordRequeued = 'push_record_requeued';
  static const clockSkewObserved = 'clock_skew_observed';

  static const pullStreamApplied = 'pull_stream_applied';
  static const pullStreamFailed = 'pull_stream_failed';
  static const inboxOutcomeApplied = 'inbox_outcome_applied';

  static const wipeInstructionReceived = 'wipe_instruction_received';
  static const wipeCompleted = 'wipe_completed';

  /// A push failed with no response and the connection pool was thrown away
  /// before retrying it once. Recorded because a silent self-repair is
  /// indistinguishable from a network that simply started working, and the
  /// difference decides whether the next person looks at the app or the link.
  static const pushConnectionReset = 'push_connection_reset';

  /// The stored active-project choice no longer exists in the mirror — the
  /// project was recreated or removed server-side. Captures made before this is
  /// noticed carry a project id the server cannot resolve.
  static const activeProjectVanished = 'active_project_vanished';

  /// The selected project still exists in the mirror but this user is no longer
  /// assigned to it, so the choice was cleared.
  ///
  /// Deliberately **not** [activeProjectVanished]. That event means "the id
  /// stopped resolving", which points at a project recreated under a new id and
  /// sends whoever reads it to the reference stream. This one means "the id
  /// resolves fine, the person was removed", which points at
  /// `identity.ProjectAssignment` on the server. Same symptom on screen, two
  /// unrelated causes, and conflating them costs the next person an afternoon.
  static const activeProjectUnassigned = 'active_project_unassigned';

  /// The set of assigned projects was replaced by an authoritative one from
  /// `/sync/reference`. Carries the count and how many mirrored communities
  /// were pruned as a result, because a device that quietly empties itself
  /// between rounds must be explainable from the sync log alone.
  static const assignedProjectsApplied = 'assigned_projects_applied';

  /// A MOB-04 capture was queued but could not be promoted into the communities
  /// mirror, so the worker who just mapped it will not see it — in the list, or
  /// in any of the seven tools whose picker reads that table. Only a capture
  /// carrying no project can reach this, which the tool now refuses at the door;
  /// it is logged rather than passed over in silence because a community that
  /// vanishes without a trace is exactly how this went unnoticed before.
  static const communityMirrorSkipped = 'community_mirror_skipped';

  // MON-04's paper path (Phase 9). Counts and outcomes only — never a filename,
  // never the header, and certainly never the bytes.
  static const mediaSheetQueued = 'media_sheet_queued';
  static const mediaSheetDuplicate = 'media_sheet_duplicate';
  static const mediaSheetParked = 'media_sheet_parked';
  static const mediaSheetFailed = 'media_sheet_failed';
  static const mediaSheetDiscarded = 'media_sheet_discarded';
  static const mediaPruned = 'media_pruned';

  /// Finished sent records cleared from the phone (mobile Phase 28).
  static const sentRecordsCleared = 'sent_records_cleared';
  static const mediaUploadDeferred = 'media_upload_deferred';
  static const mediaBudgetFull = 'media_budget_full';

  /// A TLS certificate did not match this build's configured pins (12.5). Host
  /// and port only — a refused certificate's bytes are not a measurement, and
  /// the fact that it was refused is the whole of the signal.
  static const certPinRejected = 'cert_pin_rejected';

  static const backgroundTaskRan = 'background_task_ran';
  static const diagnosticsSent = 'diagnostics_sent';
  static const diagnosticsSendUnsupported = 'diagnostics_send_unsupported';
}

enum DiagLevel { info, warn, error }

/// A durable, PII-free ring buffer (M-NFR-005, BUILD_PLAN 5.9).
///
/// Analytics and crash SDKs are banned outright in this app — no Firebase, no
/// Sentry, nothing that phones home. That ban is the whole reason this class
/// exists: when a handset in Dala stops syncing, *something* has to be able to
/// say why, and it has to be something the worker can hand over deliberately
/// rather than something that leaks continuously.
///
/// The contract with every caller: **detail carries measurements, not data.**
/// Counts, durations, HTTP statuses, error codes, stream names. Never a
/// payload, a name, a phone number, a coordinate or a token. Debug builds
/// assert on the shape that would let a payload slip in.
class DiagLog {
  DiagLog(this._db, {this.cap = 400, DateTime Function()? now})
      : _now = now ?? DateTime.now;

  final AppDatabase _db;

  /// Rows kept. Sized so a week of ordinary field use fits and a pathological
  /// retry loop still cannot grow the encrypted store without bound.
  final int cap;
  final DateTime Function() _now;

  /// Longest string a detail value may be — a tripwire, not a formatter.
  static const _maxValueChars = 120;

  Future<void> info(String event, [Map<String, Object?>? detail]) =>
      _write(DiagLevel.info, event, detail);

  Future<void> warn(String event, [Map<String, Object?>? detail]) =>
      _write(DiagLevel.warn, event, detail);

  Future<void> error(String event, [Map<String, Object?>? detail]) =>
      _write(DiagLevel.error, event, detail);

  Future<void> _write(
    DiagLevel level,
    String event,
    Map<String, Object?>? detail,
  ) async {
    final clean = _sanitize(detail);
    // Diagnostics must never be the reason a sync run fails: a full disk or a
    // closed database is not worth losing a push over. That swallow stays —
    // but it is *reported* now, because a silent one cost a full day
    // (2026-07-27).
    //
    // What happened: on device, entries carrying a detail map stopped
    // persisting while detail-free ones kept working. Nothing said so. The
    // sync log went on looking plausible — just missing every line that
    // carried a measurement — and three separate conclusions were drawn from
    // that absence before the absence itself turned out to be the bug. A
    // diagnostics buffer that cannot report its own failure is worse than no
    // buffer, because it is trusted.
    try {
      await _db.into(_db.diagEntries).insert(DiagEntriesCompanion.insert(
            at: _now(),
            level: level.name,
            event: event,
            detailJson: Value(clean == null ? null : jsonEncode(clean)),
          ));
      await _prune();
    } on Object catch (error, stack) {
      _dropped++;
      _lastDropError = '$error';

      // Loud in debug, silent in release. `FlutterError.reportError` rather
      // than a bare print: it reaches the console, `flutter run`, logcat and
      // any `FlutterError.onError` a test installs — so this is observable
      // without a debugger attached, which is the case that actually mattered
      // (the failing device was launched with `am start`, not `flutter run`).
      if (kDebugMode) {
        FlutterError.reportError(FlutterErrorDetails(
          exception: error,
          stack: stack,
          library: 'smart_commr/diagnostics',
          context: ErrorDescription(
            'writing diagnostics entry "$event"'
            '${clean == null ? ' (no detail)' : ' with detail ${clean.keys.toList()}'}'
            ' — entry #$_dropped dropped; the sync log is now incomplete',
          ),
        ));
      }
    }
  }

  /// How many entries this buffer failed to persist. Zero on a healthy device.
  ///
  /// Exposed rather than merely logged so the app can *show* it: a supervisor
  /// (or a scripted run) reading the sync log needs to know the log is lying
  /// by omission, and no amount of console output reaches them.
  int get droppedWrites => _dropped;

  /// The most recent failure's message, for the same reason.
  String? get lastDropError => _lastDropError;

  int _dropped = 0;
  String? _lastDropError;

  /// One statement, no count query: ids are monotonic, so everything more
  /// than [cap] behind the newest id is by definition the tail.
  Future<void> _prune() => _db.customStatement(
        'DELETE FROM diag_entries WHERE id <= '
        '(SELECT MAX(id) FROM diag_entries) - ?',
        [cap],
      );

  Map<String, Object?>? _sanitize(Map<String, Object?>? detail) {
    if (detail == null || detail.isEmpty) return null;
    final out = <String, Object?>{};
    for (final entry in detail.entries) {
      final value = entry.value;
      if (value == null) continue;
      assert(
        value is num || value is bool || value is String,
        'diagnostics detail takes measurements, not objects: '
        '${entry.key} is ${value.runtimeType}',
      );
      if (value is String) {
        assert(
          value.length <= _maxValueChars,
          'diagnostics detail must not carry free text: ${entry.key} is '
          '${value.length} chars — log a code, not content',
        );
        out[entry.key] = value.length <= _maxValueChars
            ? value
            : value.substring(0, _maxValueChars);
      } else {
        out[entry.key] = value;
      }
    }
    return out.isEmpty ? null : out;
  }

  /// Newest first — the order a supervisor reads in.
  Future<List<DiagEntry>> recent({int limit = 100}) =>
      (_db.select(_db.diagEntries)
            ..orderBy([(t) => OrderingTerm.desc(t.id)])
            ..limit(limit))
          .get();

  Future<void> clear() => _db.delete(_db.diagEntries).go();
}
