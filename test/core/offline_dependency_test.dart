import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_commr/core/constants/submission_state.dart';
import 'package:smart_commr/core/db/app_database.dart';
import 'package:smart_commr/core/diagnostics/diag_log.dart';
import 'package:smart_commr/core/services/device_identity_service.dart';
import 'package:smart_commr/core/sync/pull_service.dart';
import 'package:smart_commr/core/sync/push_service.dart';
import 'package:smart_commr/features/communities/data/community_repository.dart';

import '../helpers/fake_http.dart';

/// **A capture that references another capture, both made offline.**
///
/// This file exists because the class of bug it covers is invisible to every
/// other kind of test. Each record is individually valid, the schemas validate,
/// the payloads are well formed, the batch is well formed — and the second
/// record can still be impossible to file, because it names the first one by an
/// id only this device has ever seen.
///
/// The sequence is the most ordinary one in the workbook: map a community, then
/// assess it, in the same visit, with no signal. It reached production and cost
/// a worker a needs assessment on 2026-08-17, and nothing in the suite could
/// have caught it, because the suite tested records one at a time.
///
/// So the whole loop is written down here as one test: capture, push, refusal,
/// pull, re-push, acceptance. Anything that breaks a link in that chain — the
/// picker's stored value, the reference resolution at send time, the requeue on
/// UNKNOWN_REFERENCE, or `upsertFromServer`'s hop from `source_submission_id`
/// back to the local row — fails here.
void main() {
  late AppDatabase db;
  late FakeHttp http;
  late PushService push;
  late PullService pull;

  const batchPath = 'POST /api/v1/sync/batch';

  setUp(() {
    db = AppDatabase.forTesting();
    http = FakeHttp();
    final api = fakeApiClient(http);
    final diag = DiagLog(db);
    push = PushService(api, db, DeviceIdentityService(db), diag);
    pull = PullService(api, db, CommunityRepository(db), diag);
  });

  tearDown(() => db.close());

  /// A capture, queued exactly as `DraftRepository.submit` leaves one.
  Future<void> queue(String id, String tool, int seq,
      {String? communityId}) async {
    final now = DateTime.utc(2026, 8, 17, 14, seq);
    await db.into(db.submissions).insert(SubmissionsCompanion.insert(
          id: id,
          toolCode: tool,
          formVersion: 1,
          payloadJson: '{}',
          state: SubmissionState.queued.name,
          capturedAt: now,
          seq: seq,
          updatedAt: now,
          projectId: const Value('project-1'),
          communityId: Value(communityId),
        ));
    await db.into(db.outboxEntries).insert(
        OutboxEntriesCompanion.insert(submissionId: id, queuedAt: now));
  }

  Map<String, dynamic> result(String uuid, String status,
          {String? serverId, List<dynamic> errors = const []}) =>
      {
        'client_uuid': uuid,
        'server_id': serverId,
        'status': status,
        'reason': status == 'rejected'
            ? 'This record refers to a project or community that no longer '
                'exists on the server.'
            : '',
        'errors': errors,
      };

  Map<String, dynamic> batch(int no, List<Map<String, dynamic>> results,
          {Map<String, String> idMap = const {}}) =>
      {
        'batch_no': no,
        'received_at': '2026-08-17T14:00:00Z',
        'results': results,
        'id_map': idMap,
        'clock_skew_seconds': null,
      };

  test('map a community and assess it offline: both arrive, in two rounds',
      () async {
    // ---- in the field, no signal -------------------------------------------
    //
    // The community is materialized locally the moment it is queued, so the
    // assessment can name it — by its client uuid, because that is the only id
    // that exists yet. `CommunityRepository` keys the row on `submissionId`,
    // so the community and its capture share an id.
    const communityUuid = 'comm-1';
    await queue(communityUuid, 'mob04_community', 1);
    await db.into(db.communities).insert(CommunitiesCompanion.insert(
          id: communityUuid,
          projectId: 'project-1',
          settlementName: 'Sadauki',
          payloadJson: '{}',
          syncState: SubmissionState.queued.name,
          capturedAt: DateTime.utc(2026, 8, 17, 14, 1),
        ));
    await queue('assess-1', 'mob09_needs', 2, communityId: communityUuid);

    // ---- first contact ------------------------------------------------------
    //
    // The community is accepted. The assessment names something the server has
    // no foreign key for, and is refused — `create_submission` assigns
    // `data["community"]` straight to `community_id` and does no remapping of
    // its own.
    http.ok(
        batchPath,
        batch(
          1,
          [
            result(communityUuid, 'accepted', serverId: 'srv-submission-1'),
            result('assess-1', 'rejected', errors: [
              {
                'code': 'UNKNOWN_REFERENCE',
                'path': 'project',
                'message': 'Unknown project or community reference.',
              }
            ]),
          ],
          idMap: {communityUuid: 'srv-submission-1'},
        ));

    await push.drain();

    // The assessment is still queued. It is not the worker's mistake and there
    // is nothing for them to edit — it simply arrived ahead of its dependency.
    final afterFirst = await (db.select(db.submissions)
          ..where((t) => t.id.equals('assess-1')))
        .getSingle();
    expect(afterFirst.state, SubmissionState.queued.name);
    expect(afterFirst.attentionCode, isNull);

    // ---- the pull that follows ---------------------------------------------
    //
    // The Community now exists server-side and comes down with the
    // `source_submission_id` that lets `upsertFromServer` find the local row —
    // the hop through the outbox, which is the only link between an id this
    // device minted and one the server did.
    await db.into(db.refProjects).insert(
        RefProjectsCompanion.insert(id: 'project-1', name: 'Kano Round 3'));
    http.ok('GET /api/v1/projects/project-1/communities', [
      {
        'id': 'srv-community-9',
        'project': 'project-1',
        'settlement_name': 'Sadauki',
        'source_submission_id': 'srv-submission-1',
        'created_at': '2026-08-17T14:05:00Z',
      },
    ]);

    await pull.pullCommunities();

    final mirrored = await (db.select(db.communities)
          ..where((t) => t.id.equals(communityUuid)))
        .getSingleOrNull();
    expect(mirrored?.serverId, 'srv-community-9',
        reason: 'without this stamp the reference can never be resolved');

    // ---- second round -------------------------------------------------------
    //
    // The retry now carries the server's id, and lands.
    http.ok(batchPath,
        batch(2, [result('assess-1', 'accepted', serverId: 'srv-sub-2')]));
    await db.update(db.outboxEntries).write(
        const OutboxEntriesCompanion(nextAttemptAt: Value(null)));

    await push.drain();

    final sent = http.bodies.last['records'] as List;
    expect((sent.single as Map)['community'], 'srv-community-9',
        reason: 'the client uuid is meaningless as a foreign key');

    final settled = await (db.select(db.submissions)
          ..where((t) => t.id.equals('assess-1')))
        .getSingle();
    expect(settled.state, SubmissionState.synced.name);
    expect(await db.select(db.outboxEntries).get(), isEmpty);
  });
}
