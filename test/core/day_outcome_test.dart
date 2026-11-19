import 'dart:convert';

import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_commr/core/constants/submission_state.dart';
import 'package:smart_commr/core/data/project_repository.dart';
import 'package:smart_commr/core/db/app_database.dart';
import 'package:smart_commr/core/services/device_identity_service.dart';
import 'package:smart_commr/features/schedule/data/day_outcome_repository.dart';
import 'package:smart_commr/features/schedule/domain/dip_day_view.dart';

/// MOB-13 day outcome on the handset (M-MOB13-030, BUILD_PLAN phase 24): the
/// tracker's delta discipline, applied to a planned day.
void main() {
  late AppDatabase db;
  late DayOutcomeRepository repo;

  setUp(() {
    db = AppDatabase.forTesting();
    repo = DayOutcomeRepository(
        db, DeviceIdentityService(db), ProjectRepository(db));
  });
  tearDown(() => db.close());

  Map<String, dynamic> payload({
    String status = '',
    int version = 1,
    String implementation = 'upcoming',
  }) =>
      {
        'id': 'day-1',
        'day_date': '2026-10-05',
        'settlement_name': 'Kofar Mata',
        'outcome': {
          'status': status,
          'reason_code': '',
          'comment': '',
          'by': null,
          'at': null,
          'outcome_version': version,
        },
        'implementation_status': implementation,
      };

  Future<void> seedDay({
    String id = 'day-1',
    Map<String, dynamic>? doc,
    DateTime? date,
  }) =>
      db.into(db.dipDays).insert(DipDaysCompanion.insert(
            id: id,
            teamId: 'T-04',
            dayDate: date ?? DateTime(2026, 10, 5),
            settlement: 'Kofar Mata',
            planId: const Value('plan-1'),
            projectId: const Value('proj-a'),
            payloadJson: Value(jsonEncode(doc ?? payload())),
          ));

  Future<DipDay> day([String id = 'day-1']) =>
      (db.select(db.dipDays)..where((t) => t.id.equals(id))).getSingle();

  Future<Submission> carrier(String id) =>
      (db.select(db.submissions)..where((t) => t.id.equals(id))).getSingle();

  test('recording queues one carrier in the contract shape and keeps the base',
      () async {
    await seedDay();
    expect(
        await repo.record('day-1',
            status: 'partially_achieved',
            reasonCode: 'insecurity',
            comment: 'Two streets skipped'),
        isTrue);

    final row = await day();
    expect(row.pendingSubmissionId, isNotNull);
    expect(jsonDecode(row.pendingOutcomeJson!), {
      'status': 'partially_achieved',
      'reason_code': 'insecurity',
      'comment': 'Two streets skipped',
    });
    // The server's copy is untouched — only the delta moves.
    expect(DipDayView.fromRow(row).outcome!.status, '');
    expect(DipDayView.fromRow(row).shownStatus, 'partially_achieved');

    final sub = await carrier(row.pendingSubmissionId!);
    expect(sub.toolCode, 'mob13_day_outcome');
    expect(sub.state, SubmissionState.queued.name);
    expect(sub.projectId, 'proj-a');
    expect(jsonDecode(sub.payloadJson), {
      'dip_day': 'day-1',
      'outcome_version': 1,
      'status': 'partially_achieved',
      'reason_code': 'insecurity',
      'comment': 'Two streets skipped',
    });
    final outbox = await db.select(db.outboxEntries).get();
    expect(outbox.map((o) => o.submissionId), [sub.id]);
  });

  test('"achieved" clears the reason, and a second save replaces the first carrier',
      () async {
    await seedDay();
    await repo.record('day-1', status: 'not_achieved', reasonCode: 'weather');
    final first = (await day()).pendingSubmissionId!;
    await repo.record('day-1', status: 'achieved', reasonCode: 'weather');
    final row = await day();
    expect(row.pendingSubmissionId, isNot(first));
    expect(jsonDecode(row.pendingOutcomeJson!)['reason_code'], '');
    expect(await db.select(db.submissions).get(), hasLength(1),
        reason: 'the superseded carrier is removed, not left in My Work');
    expect(await db.select(db.outboxEntries).get(), hasLength(1));
  });

  test('an accepted carrier folds into the base and steps the version', () async {
    await seedDay();
    await repo.record('day-1', status: 'achieved');
    final id = (await day()).pendingSubmissionId!;
    await (db.update(db.submissions)..where((t) => t.id.equals(id))).write(
        SubmissionsCompanion(state: Value(SubmissionState.approved.name)));

    await repo.reconcile();
    final view = DipDayView.fromRow(await day());
    expect(view.pendingOutcome, isNull);
    expect(view.outcome!.status, 'achieved');
    expect(view.outcome!.version, 2);
    expect(view.implementationStatus, 'achieved');
    expect(view.shownStatus, 'achieved');
  });

  test('a stale rejection adopts the server row and keeps the edit pending',
      () async {
    await seedDay();
    await repo.record('day-1', status: 'achieved');
    final id = (await day()).pendingSubmissionId!;
    await (db.update(db.submissions)..where((t) => t.id.equals(id))).write(
      SubmissionsCompanion(
        state: Value(SubmissionState.needsAttention.name),
        attentionDetailJson: Value(jsonEncode([
          {
            'error_code': 'STALE_ROW_VERSION',
            'current_row': {
              'status': 'not_achieved',
              'reason_code': 'insecurity',
              'comment': '',
              'by': {'id': 'u-2', 'name': 'Sani Bello'},
              'at': '2026-10-05T18:00:00+01:00',
              'outcome_version': 2,
            },
          }
        ])),
      ),
    );

    await repo.reconcile();
    final view = DipDayView.fromRow(await day());
    expect(view.outcome!.status, 'not_achieved');
    expect(view.outcome!.version, 2);
    expect(view.outcome!.byName, 'Sani Bello');
    expect(view.implementationStatus, 'not_achieved');
    expect(view.pendingOutcome!['status'], 'achieved',
        reason: 'the worker still sees what they had tried');
    expect(await repo.needsReapply('day-1'), isTrue);

    // Saving again presents the adopted version.
    await repo.record('day-1', status: 'achieved');
    final sub = await carrier((await day()).pendingSubmissionId!);
    expect(jsonDecode(sub.payloadJson)['outcome_version'], 2);
    expect(await repo.needsReapply('day-1'), isFalse);
  });

  test('discarding removes the carrier and the pending edit', () async {
    await seedDay();
    await repo.record('day-1', status: 'achieved');
    await repo.discardPending('day-1');
    final row = await day();
    expect(row.pendingOutcomeJson, isNull);
    expect(row.pendingSubmissionId, isNull);
    expect(await db.select(db.submissions).get(), isEmpty);
    expect(await db.select(db.outboxEntries).get(), isEmpty);
  });

  test('a vanished carrier stops claiming the edit is on its way', () async {
    await seedDay();
    await repo.record('day-1', status: 'achieved');
    await db.delete(db.submissions).go();
    await repo.reconcile();
    expect((await day()).pendingSubmissionId, isNull);
  });

  test('hasArrived is true from the day itself, not before', () {
    final now = DateTime.now();
    DipDayView at(DateTime d) => DipDayView(id: 'x', date: d, settlement: 's');
    expect(at(now).hasArrived, isTrue);
    expect(at(now.subtract(const Duration(days: 1))).hasArrived, isTrue);
    expect(at(now.add(const Duration(days: 1))).hasArrived, isFalse);
  });

  test('a day with no outcome derives its status from the server field', () async {
    await seedDay(doc: payload(implementation: 'not_reported'));
    final view = DipDayView.fromRow(await day());
    expect(view.outcome!.isRecorded, isFalse);
    expect(view.shownStatus, 'not_reported');
  });
}
