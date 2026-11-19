import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:uuid/uuid.dart';

import '../../../core/constants/submission_state.dart';
import '../../../core/data/project_repository.dart';
import '../../../core/db/app_database.dart';
import '../../../core/services/device_identity_service.dart';
import '../domain/dip_day_view.dart';
import 'dip_day_repository.dart' show decodeMap;

/// Records what became of a planned day (M-MOB13-030, W-MOB13-060).
///
/// The one writer the schedule has, kept apart from [DipDayRepository] on
/// purpose: that one is read-only by design and stays so. What this writes is
/// not the plan — it is the team's answer to "was this day achieved?", and it
/// travels as a **row delta**, the MON-01 shape reused whole (sync contract
/// §7.16): one carrier submission `mob13_day_outcome` per save, applied and
/// auto-approved inside the batch, refused with `STALE_ROW_VERSION` and the
/// server's `current_row` when somebody recorded the day first.
///
/// Same discipline as `TrackerRowRepository`: the server's copy in
/// `payload_json` is the base and is never edited locally; only the pending
/// edit moves, in two columns a pull carries across. [reconcile] folds a landed
/// edit in and adopts a refreshed row from a stale rejection.
class DayOutcomeRepository {
  DayOutcomeRepository(this._db, this._device, this._projects);

  final AppDatabase _db;
  final DeviceIdentityService _device;
  final ProjectRepository _projects;

  static const toolCode = 'mob13_day_outcome';
  static const staleErrorCode = 'STALE_ROW_VERSION';

  /// Queue an outcome for [dayId]. Returns false when the day is not cached.
  Future<bool> record(
    String dayId, {
    required String status,
    String? reasonCode,
    String? comment,
  }) async {
    final row = await _row(dayId);
    if (row == null) return false;
    final base = DayOutcome.fromPayload(decodeMap(row.payloadJson)['outcome']);
    final change = <String, dynamic>{
      'status': status,
      'reason_code': status == 'achieved' ? '' : (reasonCode ?? ''),
      'comment': comment ?? '',
    };

    final submissionId = const Uuid().v7();
    final now = DateTime.now();
    // The day's own project first, the chip only as a fallback — the row was
    // sent down under a project; the chip describes what a worker is about to
    // capture, not a row the server already filed (TrackerRowRepository's rule).
    final projectId = row.projectId ?? (await _projects.activeProject())?.id;

    await _db.transaction(() async {
      // A carrier that will never succeed (stale, refused) is removed, not left
      // behind: the server rolled it back entirely, so nothing of the worker's
      // is lost — their answer rides the new one.
      final previous = row.pendingSubmissionId;
      if (previous != null) await _deleteCarrier(previous);

      final seq = await _device.nextSeq();
      await _db.into(_db.submissions).insert(SubmissionsCompanion.insert(
            id: submissionId,
            toolCode: toolCode,
            formVersion: 1,
            payloadJson: jsonEncode({
              'dip_day': dayId,
              'outcome_version': base?.version ?? 1,
              ...change,
            }),
            state: SubmissionState.queued.name,
            capturedAt: now,
            seq: seq,
            updatedAt: now,
            projectId: Value(projectId),
          ));
      await _db.into(_db.outboxEntries).insert(
            OutboxEntriesCompanion.insert(
                submissionId: submissionId, queuedAt: now),
          );
      await _update(dayId).write(DipDaysCompanion(
        pendingOutcomeJson: Value(jsonEncode(change)),
        pendingSubmissionId: Value(submissionId),
      ));
    });
    return true;
  }

  /// Abandon an unsent outcome.
  Future<void> discardPending(String dayId) async {
    final row = await _row(dayId);
    if (row == null) return;
    await _db.transaction(() async {
      final carrier = row.pendingSubmissionId;
      if (carrier != null) await _deleteCarrier(carrier);
      await _update(dayId).write(const DipDaysCompanion(
        pendingOutcomeJson: Value(null),
        pendingSubmissionId: Value(null),
      ));
    });
  }

  /// Fold landed outcomes into the base and adopt the server's row from a stale
  /// rejection. Called on read (the schedule's load), for the reason
  /// `TrackerRowRepository` gives: an auto-approved delta produces no inbox
  /// outcome, so the batch response is the only signal and reading it back here
  /// keeps that in one place.
  Future<void> reconcile() async {
    final rows = await (_db.select(_db.dipDays)
          ..where((t) => t.pendingSubmissionId.isNotNull()))
        .get();
    for (final row in rows) {
      final carrier = await (_db.select(_db.submissions)
            ..where((t) => t.id.equals(row.pendingSubmissionId!))
            ..limit(1))
          .getSingleOrNull();
      if (carrier == null) {
        await _update(row.id).write(const DipDaysCompanion(
          pendingOutcomeJson: Value(null),
          pendingSubmissionId: Value(null),
        ));
        continue;
      }

      final payload = decodeMap(row.payloadJson);
      final state = carrier.state;
      if (state == SubmissionState.synced.name ||
          state == SubmissionState.approved.name) {
        // Applied server-side; the plan's `updated_at` moved, so the next pull
        // replaces this with the authoritative copy. Until then, read right.
        final pending = decodeMap(row.pendingOutcomeJson);
        final current = (payload['outcome'] as Map?)?.cast<String, dynamic>() ??
            const <String, dynamic>{};
        final version = (current['outcome_version'] as num?)?.toInt() ?? 1;
        final status = (pending['status'] as String?) ?? '';
        await _update(row.id).write(DipDaysCompanion(
          payloadJson: Value(jsonEncode({
            ...payload,
            'outcome': {
              ...current,
              ...pending,
              'outcome_version': version + 1,
            },
            'implementation_status':
                status.isEmpty ? payload['implementation_status'] : status,
          })),
          pendingOutcomeJson: const Value(null),
          pendingSubmissionId: const Value(null),
        ));
        continue;
      }

      // Somebody recorded the day first: adopt the server's row as the base and
      // keep the worker's answer pending so they can see what they had tried.
      final serverRow = _staleRowFrom(carrier);
      if (serverRow != null) {
        final status = (serverRow['status'] as String?) ?? '';
        await _update(row.id).write(DipDaysCompanion(
          payloadJson: Value(jsonEncode({
            ...payload,
            'outcome': serverRow,
            if (status.isNotEmpty) 'implementation_status': status,
          })),
        ));
      }
    }
  }

  /// Whether [dayId]'s pending outcome was refused as stale — the card shows a
  /// re-apply notice, and the next [record] presents the adopted version.
  Future<bool> needsReapply(String dayId) async {
    final row = await _row(dayId);
    final carrierId = row?.pendingSubmissionId;
    if (carrierId == null) return false;
    final carrier = await (_db.select(_db.submissions)
          ..where((t) => t.id.equals(carrierId))
          ..limit(1))
        .getSingleOrNull();
    return _staleRowFrom(carrier) != null;
  }

  Future<DipDay?> _row(String id) => (_db.select(_db.dipDays)
        ..where((t) => t.id.equals(id))
        ..limit(1))
      .getSingleOrNull();

  UpdateStatement<$DipDaysTable, DipDay> _update(String id) =>
      _db.update(_db.dipDays)..where((t) => t.id.equals(id));

  Future<void> _deleteCarrier(String submissionId) async {
    await (_db.delete(_db.outboxEntries)
          ..where((t) => t.submissionId.equals(submissionId)))
        .go();
    await (_db.delete(_db.submissions)..where((t) => t.id.equals(submissionId)))
        .go();
  }

  /// The `current_row` from a `STALE_ROW_VERSION` rejection, if this carrier
  /// carries one. Same entry shape as a tracker row's (`error_code`, not
  /// `code`), which is what lets the server answer both with one code path.
  Map<String, dynamic>? _staleRowFrom(Submission? carrier) {
    if (carrier == null ||
        carrier.state != SubmissionState.needsAttention.name) {
      return null;
    }
    final detail = carrier.attentionDetailJson;
    if (detail == null || detail.isEmpty) return null;
    final decoded = jsonDecode(detail);
    if (decoded is! List) return null;
    for (final entry in decoded) {
      if (entry is! Map) continue;
      if (entry['error_code'] != staleErrorCode) continue;
      final current = entry['current_row'];
      if (current is Map) return current.cast<String, dynamic>();
    }
    return null;
  }
}
