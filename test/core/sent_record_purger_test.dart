import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:smart_commr/core/constants/submission_state.dart';
import 'package:smart_commr/core/db/app_database.dart';
import 'package:smart_commr/core/diagnostics/diag_log.dart';
import 'package:smart_commr/core/sync/sent_record_purger.dart';

/// Mobile Phase 28: clearing finished sent records, by hand or after a while.
///
/// "Finished" is the whole design — each test below is one reason a sent
/// record must stay on the phone, and the last ones are what does go.
void main() {
  late AppDatabase db;
  late SentRecordPurger purger;
  final now = DateTime.utc(2026, 10, 12);

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    db = AppDatabase.forTesting();
    purger = SentRecordPurger(db, await SharedPreferences.getInstance(), DiagLog(db));
  });
  tearDown(() => db.close());

  Future<void> record(
    String id, {
    String state = 'approved',
    String tool = 'mob05_stakeholder',
    Map<String, dynamic> payload = const {},
    String? linkedTo,
    DateTime? updatedAt,
  }) =>
      db.into(db.submissions).insert(SubmissionsCompanion.insert(
            id: id,
            toolCode: tool,
            formVersion: 1,
            payloadJson: jsonEncode(payload),
            state: state,
            capturedAt: now,
            seq: 1,
            linkedTo: Value(linkedTo),
            updatedAt: updatedAt ?? now,
          ));

  Future<List<String>> clearable({DateTime? olderThan}) async =>
      [for (final s in await purger.candidates(olderThan: olderThan)) s.id];

  test('only approved or superseded records are finished', () async {
    await record('a', state: SubmissionState.approved.name);
    await record('s', state: SubmissionState.superseded.name);
    for (final state in ['draft', 'queued', 'synced', 'underReview', 'needsAttention']) {
      await record(state, state: state);
    }
    expect(await clearable(), unorderedEquals(['a', 's']));
  });

  test('a record still in the outbox stays', () async {
    await record('a');
    await db.into(db.outboxEntries).insert(
        OutboxEntriesCompanion.insert(submissionId: 'a', queuedAt: now));
    expect(await clearable(), isEmpty);
  });

  test('a record a tracker row or DIP day waits on stays', () async {
    await record('t');
    await record('d');
    await db.into(db.trackerRows).insert(TrackerRowsCompanion.insert(
          rowId: 'r1',
          communityId: 'c1',
          rowVersion: 1,
          fieldsJson: '{}',
          updatedAt: now,
          pendingSubmissionId: const Value('t'),
        ));
    await db.into(db.dipDays).insert(DipDaysCompanion.insert(
          id: 'day1',
          teamId: 'team',
          dayDate: now,
          settlement: 'X',
          pendingSubmissionId: const Value('d'),
        ));
    expect(await clearable(), isEmpty);
  });

  test('a record an unfinished capture names, or fixes, stays', () async {
    await record('named');
    await record('fixed');
    await record('draft', state: 'draft', payload: {'source': 'named'});
    await record('fix', state: 'queued', linkedTo: 'fixed');
    expect(await clearable(), isEmpty);
  });

  test('tools other captures pick from are never cleared', () async {
    for (final tool in SentRecordPurger.sourceTools) {
      await record(tool, tool: tool);
    }
    expect(await clearable(), isEmpty);
  });

  test('a community capture waits for its community to have a server id', () async {
    await record('comm', tool: 'mob04_community');
    await db.into(db.communities).insert(CommunitiesCompanion.insert(
          id: 'comm',
          projectId: 'p1',
          settlementName: 'Alpha',
          payloadJson: '{}',
          syncState: 'approved',
          capturedAt: now,
        ));
    expect(await clearable(), isEmpty);

    await (db.update(db.communities)..where((t) => t.id.equals('comm')))
        .write(const CommunitiesCompanion(serverId: Value('srv-1')));
    expect(await clearable(), ['comm']);
  });

  test('a record with a photo not yet delivered stays', () async {
    await record('rep', tool: 'rep01_activity');
    await db.into(db.mediaIndexEntries).insert(MediaIndexEntriesCompanion.insert(
          sha256: 'abc',
          path: '/nowhere/abc',
          kind: 'activity_photo',
          submissionId: const Value('rep'),
          uploadState: 'pending',
          bytes: 10,
          createdAt: now,
        ));
    expect(await clearable(), isEmpty);
  });

  test('retention: only records last changed before the cut-off', () async {
    await record('old', updatedAt: now.subtract(const Duration(days: 40)));
    await record('new', updatedAt: now.subtract(const Duration(days: 5)));
    expect(await clearable(olderThan: now.subtract(const Duration(days: 30))), ['old']);
  });

  test('clearing removes the rows, their media rows and files', () async {
    final dir = await Directory.systemTemp.createTemp('purge');
    final file = File('${dir.path}/photo')..writeAsStringSync('x');
    await record('rep', tool: 'rep01_activity');
    await db.into(db.mediaIndexEntries).insert(MediaIndexEntriesCompanion.insert(
          sha256: 'abc',
          path: file.path,
          kind: 'activity_photo',
          submissionId: const Value('rep'),
          uploadState: 'parked',
          bytes: 1,
          createdAt: now,
        ));
    await record('keep', state: 'underReview');

    expect(await purger.clearNow(), 1);

    expect([for (final s in await db.select(db.submissions).get()) s.id], ['keep']);
    expect(await db.select(db.mediaIndexEntries).get(), isEmpty);
    expect(file.existsSync(), isFalse);
    await dir.delete(recursive: true);
  });

  test('auto-clear honours the setting and runs at most daily', () async {
    await record('old', updatedAt: now.subtract(const Duration(days: 40)));
    expect(purger.retentionDays, 30);

    await purger.setRetentionDays(0);
    expect(await purger.autoClear(now: now), 0, reason: 'Never');

    await purger.setRetentionDays(30);
    expect(await purger.autoClear(now: now), 1);

    await record('old2', updatedAt: now.subtract(const Duration(days: 40)));
    expect(await purger.autoClear(now: now.add(const Duration(hours: 2))), 0,
        reason: 'once a day');
    expect(await purger.autoClear(now: now.add(const Duration(days: 1, hours: 1))), 1);
  });
}
