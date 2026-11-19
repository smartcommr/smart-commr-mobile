import 'dart:convert';
import 'dart:math';

import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_commr/core/constants/submission_state.dart';
import 'package:smart_commr/core/db/app_database.dart';
import 'package:smart_commr/core/diagnostics/diag_log.dart';
import 'package:smart_commr/core/services/device_identity_service.dart';
import 'package:smart_commr/core/sync/push_service.dart';
import 'package:smart_commr/features/communities/data/community_repository.dart';

import '../helpers/fake_http.dart';

/// Mobile Phase 28: a record naming a community mapped on this phone goes out
/// only once the server holds that community's MOB-04 (W-SYS-026 ordering).
///
/// The server links a record to a pending community by the MOB-04's
/// client_uuid, but only a MOB-04 it has received — a record that overtakes its
/// community is refused UNKNOWN_REFERENCE. Seq order normally prevents that; a
/// MOB-04 in backoff, or sent back for a fix, would not.
void main() {
  late AppDatabase db;
  late FakeHttp http;
  late PushService push;

  const batchPath = 'POST /api/v1/sync/batch';

  setUp(() async {
    db = AppDatabase.forTesting();
    http = FakeHttp();
    push = PushService(fakeApiClient(http), db, DeviceIdentityService(db),
        DiagLog(db),
        random: Random(7));
    await db.kvPut(DeviceIdentityService.deviceIdKey, 'handset-TEST');
  });
  tearDown(() => db.close());

  Future<void> capture(
    String id, {
    required int seq,
    String tool = 'mob09_needs',
    String? community,
    String state = 'queued',
    bool outbox = true,
    DateTime? nextAttemptAt,
  }) async {
    final now = DateTime.utc(2026, 10, 12, 9, seq);
    await db.into(db.submissions).insert(SubmissionsCompanion.insert(
          id: id,
          toolCode: tool,
          formVersion: 1,
          projectId: const Value('p1'),
          communityId: Value(community),
          payloadJson: jsonEncode({if (community != null) 'community': community}),
          state: state,
          capturedAt: now,
          seq: seq,
          updatedAt: now,
        ));
    if (outbox) {
      await db.into(db.outboxEntries).insert(OutboxEntriesCompanion.insert(
          submissionId: id,
          queuedAt: now,
          nextAttemptAt: Value(nextAttemptAt)));
    }
  }

  Map<String, dynamic> ok(int batch, List<String> ids) => {
        'batch_no': batch,
        'received_at': '2026-10-12T09:00:00Z',
        'results': [
          for (final id in ids)
            {'client_uuid': id, 'server_id': 's-$id', 'status': 'accepted', 'reason': '', 'errors': []},
        ],
        'id_map': {for (final id in ids) id: 's-$id'},
        'clock_skew_seconds': null,
      };

  List<String> sentIn(int request) => [
        for (final r in http.bodies[request]['records'] as List)
          (r as Map<String, dynamic>)['client_uuid'] as String,
      ];

  test('rides in the same batch behind its community', () async {
    await capture('comm', seq: 1, tool: 'mob04_community');
    await capture('assess', seq: 2, community: 'comm');
    http.ok(batchPath, ok(1, ['comm', 'assess']));

    await push.drain();

    expect(sentIn(0), ['comm', 'assess']);
  });

  test('waits while its community is in backoff, then goes', () async {
    await capture('comm', seq: 1, tool: 'mob04_community',
        nextAttemptAt: DateTime.now().add(const Duration(hours: 1)));
    await capture('assess', seq: 2, community: 'comm');
    await capture('other', seq: 3);
    http.ok(batchPath, ok(1, ['other']));

    await push.drain();

    expect(sentIn(0), ['other']);
    final held = await (db.select(db.outboxEntries)
          ..where((t) => t.submissionId.equals('assess')))
        .getSingleOrNull();
    expect(held, isNotNull, reason: 'held, not dropped');
    expect(held!.batchNo, isNull);
  });

  test('waits while its community needs a fix', () async {
    await capture('comm', seq: 1, tool: 'mob04_community',
        state: SubmissionState.needsAttention.name, outbox: false);
    await capture('assess', seq: 2, community: 'comm');

    await push.drain();

    expect(http.bodies, isEmpty);
  });

  test('goes once its community has been accepted', () async {
    await capture('comm', seq: 1, tool: 'mob04_community',
        state: SubmissionState.synced.name, outbox: false);
    await capture('assess', seq: 2, community: 'comm');
    http.ok(batchPath, ok(1, ['assess']));

    await push.drain();

    expect(sentIn(0), ['assess']);
  });

  test("a community's fix takes its unsent dependents with it", () async {
    // The fix has its own client_uuid; the server back-fills against the one it
    // approves, so a record left naming the rejected one would never link.
    await capture('comm', seq: 1, tool: 'mob04_community',
        state: SubmissionState.needsAttention.name, outbox: false);
    await capture('assess', seq: 2, community: 'comm');
    await capture('draft', seq: 0, community: 'comm', state: 'draft', outbox: false);
    await capture('sent', seq: 3, community: 'comm',
        state: SubmissionState.synced.name, outbox: false);

    final moved = await CommunityRepository(db)
        .repointDependents(from: 'comm', to: 'comm-fix');

    expect(moved, 2);
    Future<Submission> row(String id) =>
        (db.select(db.submissions)..where((t) => t.id.equals(id))).getSingle();
    for (final id in ['assess', 'draft']) {
      final r = await row(id);
      expect(r.communityId, 'comm-fix');
      expect(jsonDecode(r.payloadJson)['community'], 'comm-fix');
    }
    expect((await row('sent')).communityId, 'comm',
        reason: 'the server already has it; it cannot be rewritten from here');
  });
}
