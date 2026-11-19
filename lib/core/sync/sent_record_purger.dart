import 'dart:io';

import 'package:drift/drift.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../constants/submission_state.dart';
import '../db/app_database.dart';
import '../diagnostics/diag_log.dart';
import 'sync_keys.dart';

/// Clears **finished** sent records from the phone (mobile Phase 28).
///
/// A sent record is kept after its push so a review outcome arriving later has
/// a row to land on, and so the worker can open what they sent. Once the web
/// has *approved* it — or a fix has superseded it — neither reason holds, and
/// the rows only pile up. This removes those, by hand from Settings → Storage,
/// or automatically after [retentionDays].
///
/// "Finished" is narrower than "sent" on purpose:
/// * under review / synced rows stay — a rejection can still arrive, and
///   `PullService._applyOutcome` drops an outcome whose row is gone, so the
///   worker would never see the fix they owe;
/// * a record something else on the phone still points at stays — a tracker row
///   or DIP day waiting on it, an unfinished capture naming it, a fix chain;
/// * tools other captures pick from stay ([sourceTools]): clearing an approved
///   assessment would empty the prioritization picker that lists it;
/// * a community capture stays until its community has a server id, or the next
///   pull would not recognise the community as this device's and duplicate it;
/// * a record with a photo not yet delivered stays, or the uploader would hold
///   that photo back forever waiting for a report that no longer exists.
///
/// Communities, stakeholders and reference data are never touched: they are
/// mirrors of the server, not the worker's sent copies.
class SentRecordPurger {
  SentRecordPurger(this._db, this._prefs, this._diag);

  final AppDatabase _db;
  final SharedPreferences _prefs;
  final DiagLog _diag;

  /// SharedPreferences key: days to keep a finished record; 0 = never clear.
  /// In preferences rather than the database so the background isolate reads
  /// it before opening anything, and a sign-out keeps the worker's choice.
  static const retentionKey = 'sent_retention_days';
  static const defaultRetentionDays = 30;
  static const retentionChoices = [7, 30, 90, 0];

  /// Tools whose captures are offered as answers in later captures
  /// (`ReferenceRepository._submissions` and the `*_source.dart` readers).
  static const sourceTools = {
    'mob09_needs',
    'mob10_prioritization',
    'mob11_problem_tree',
    'rep07_tally',
    'mon04_attendance',
  };

  static const _finished = [
    SubmissionState.approved,
    SubmissionState.superseded
  ];
  static const _communityTool = 'mob04_community';

  int get retentionDays => _prefs.getInt(retentionKey) ?? defaultRetentionDays;

  Future<void> setRetentionDays(int days) => _prefs.setInt(retentionKey, days);

  /// The finished records that may be cleared, last changed before [olderThan]
  /// (all of them when null).
  Future<List<Submission>> candidates({DateTime? olderThan}) async {
    final finished = await (_db.select(_db.submissions)
          ..where((t) {
            final done = t.state.isIn([for (final s in _finished) s.name]) &
                t.toolCode.isNotIn(sourceTools);
            return olderThan == null
                ? done
                : done & t.updatedAt.isSmallerThanValue(olderThan);
          }))
        .get();
    if (finished.isEmpty) return const [];
    final ids = {for (final s in finished) s.id};

    final queued = {
      for (final e in await _db.select(_db.outboxEntries).get()) e.submissionId,
    };
    final pinned = <String>{
      for (final r in await (_db.select(_db.trackerRows)
            ..where((t) => t.pendingSubmissionId.isIn(ids)))
          .get())
        r.pendingSubmissionId!,
      for (final d in await (_db.select(_db.dipDays)
            ..where((t) => t.pendingSubmissionId.isIn(ids)))
          .get())
        d.pendingSubmissionId!,
    };
    // Anything unfinished that names one of these, in its answers or as the
    // record it fixes.
    final open = await (_db.select(_db.submissions)
          ..where((t) => t.state.isNotIn([for (final s in _finished) s.name])))
        .get();
    final referenced = <String>{
      for (final o in open)
        for (final id in ids)
          if (o.linkedTo == id || o.payloadJson.contains(id)) id,
    };
    final communitiesWithServerId = {
      for (final c in await (_db.select(_db.communities)
            ..where((t) => t.id.isIn(ids) & t.serverId.isNotNull()))
          .get())
        c.id,
    };
    final undelivered = {
      for (final m in await (_db.select(_db.mediaIndexEntries)
            ..where((t) =>
                t.submissionId.isIn(ids) &
                t.uploadState.isNotIn(const ['parked', 'confirmed'])))
          .get())
        m.submissionId!,
    };

    return [
      for (final s in finished)
        if (!queued.contains(s.id) &&
            !pinned.contains(s.id) &&
            !referenced.contains(s.id) &&
            !undelivered.contains(s.id) &&
            (s.toolCode != _communityTool ||
                communitiesWithServerId.contains(s.id)))
          s,
    ];
  }

  /// How many finished records could be cleared right now.
  Future<int> clearableCount() async => (await candidates()).length;

  /// Clear every clearable finished record now (Settings → Storage).
  Future<int> clearNow() async => _clear(await candidates(), trigger: 'manual');

  /// The automatic clear: records older than the retention setting, at most
  /// once a day. Never throws — failing to tidy up must not fail a sync.
  Future<int> autoClear({DateTime? now}) async {
    try {
      final days = retentionDays;
      if (days <= 0) return 0;
      final at = now ?? DateTime.now();
      final last =
          DateTime.tryParse(await _db.kvGet(SyncKeys.lastSentPurgeAt) ?? '');
      if (last != null && at.difference(last) < const Duration(days: 1)) {
        return 0;
      }
      final cleared = await _clear(
        await candidates(olderThan: at.subtract(Duration(days: days))),
        trigger: 'auto',
      );
      await _db.kvPut(SyncKeys.lastSentPurgeAt, at.toIso8601String());
      return cleared;
    } on Object {
      await _diag.warn(
          DiagEvent.sentRecordsCleared, {'trigger': 'auto', 'error': true});
      return 0;
    }
  }

  Future<int> _clear(List<Submission> records,
      {required String trigger}) async {
    if (records.isEmpty) return 0;
    final ids = [for (final s in records) s.id];
    final media = await (_db.select(_db.mediaIndexEntries)
          ..where((t) => t.submissionId.isIn(ids)))
        .get();
    await _db.transaction(() async {
      await (_db.delete(_db.mediaIndexEntries)
            ..where((t) => t.submissionId.isIn(ids)))
          .go();
      await (_db.delete(_db.submissions)..where((t) => t.id.isIn(ids))).go();
    });
    // Files after the commit: a crash between leaves an orphan file, never a
    // row pointing at a missing one.
    for (final m in media) {
      final file = File(m.path);
      if (await file.exists()) await file.delete();
    }
    await _diag.info(DiagEvent.sentRecordsCleared, {
      'trigger': trigger,
      'records': ids.length,
      'media': media.length,
    });
    return ids.length;
  }
}
