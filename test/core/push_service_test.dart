import 'dart:convert';
import 'dart:math';

import 'package:drift/drift.dart' show OrderingTerm, Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_commr/core/constants/submission_state.dart';
import 'package:smart_commr/core/db/app_database.dart';
import 'package:smart_commr/core/diagnostics/diag_log.dart';
import 'package:smart_commr/core/network/api_exception.dart';
import 'package:smart_commr/core/services/device_identity_service.dart';
import 'package:smart_commr/core/sync/push_service.dart';
import 'package:smart_commr/core/sync/sync_keys.dart';

import '../helpers/fake_http.dart';

/// The push path (BUILD_PLAN 5.2, M-DATA-001, P-QA-2).
///
/// The tests that matter most here are the ones about interruption. A field
/// worker cannot re-collect a capture and cannot un-duplicate a community, so
/// "a kill between send and apply produces neither loss nor a second record"
/// is the property this file exists to hold down.
void main() {
  late AppDatabase db;
  late FakeHttp http;
  late DeviceIdentityService device;
  late PushService push;

  const batchPath = 'POST /api/v1/sync/batch';

  setUp(() async {
    db = AppDatabase.forTesting();
    http = FakeHttp();
    device = DeviceIdentityService(db);
    push = PushService(
      fakeApiClient(http),
      db,
      device,
      DiagLog(db),
      // Deterministic jitter, so a backoff assertion is about the policy and
      // not about today's dice.
      random: Random(7),
    );
    await db.kvPut(DeviceIdentityService.deviceIdKey, 'handset-TEST');
  });

  tearDown(() => db.close());

  /// Queues a submission the way DraftRepository.submit does.
  Future<String> queue(
    String id, {
    required int seq,
    String toolCode = 'mob04_community',
    Map<String, dynamic> payload = const {'settlement_name': 'Dawakin Kudu'},
    String? projectId = 'project-1',
  }) async {
    final now = DateTime.utc(2026, 7, 26, 9, seq);
    await db.into(db.submissions).insert(SubmissionsCompanion.insert(
          id: id,
          toolCode: toolCode,
          formVersion: 1,
          projectId: Value(projectId),
          payloadJson: jsonEncode(payload),
          state: SubmissionState.queued.name,
          capturedAt: now,
          seq: seq,
          updatedAt: now,
        ));
    await db.into(db.outboxEntries).insert(
        OutboxEntriesCompanion.insert(submissionId: id, queuedAt: now));
    return id;
  }

  Map<String, dynamic> accepted(String clientUuid, String serverId) => {
        'client_uuid': clientUuid,
        'server_id': serverId,
        'status': 'accepted',
        'reason': '',
        'errors': <dynamic>[],
      };

  Map<String, dynamic> batchResponse(
    int batchNo,
    List<Map<String, dynamic>> results, {
    Map<String, String> idMap = const {},
    double? skew,
  }) =>
      {
        'batch_no': batchNo,
        'received_at': '2026-07-26T09:03:11.512Z',
        'results': results,
        'id_map': idMap,
        'clock_skew_seconds': skew,
      };

  // ------------------------------------------------------------- happy path --

  test('a queued capture is sent, marked synced, and leaves the outbox',
      () async {
    await queue('c1', seq: 1);
    http.ok(batchPath,
        batchResponse(1, [accepted('c1', 'server-1')], idMap: {'c1': 'server-1'}));

    final report = await push.drain();

    expect(report.accepted, 1);
    expect(report.sent, 1);
    final row = await db.select(db.submissions).getSingle();
    expect(row.state, SubmissionState.synced.name);
    expect(row.serverId, 'server-1');
    expect(await db.select(db.outboxEntries).get(), isEmpty);
  });

  test('the batch is keyed device_id:batch_no and numbered from 1', () async {
    await queue('c1', seq: 1);
    http.ok(batchPath, batchResponse(1, [accepted('c1', 's1')]));

    await push.drain();

    expect(http.bodies.single['device_id'], 'handset-TEST');
    expect(http.bodies.single['batch_no'], 1);
    expect(http.seen.single.headers['Idempotency-Key'], 'handset-TEST:1');
    expect(await db.kvGet(SyncKeys.batchCounter), '1');
  });

  test('records travel in seq order, never capture-time order', () async {
    // Seq is the trusted signal: this device's clock says the third capture
    // happened first, which is exactly the situation seq exists for.
    await queue('c3', seq: 3);
    await queue('c1', seq: 1);
    await queue('c2', seq: 2);
    await (db.update(db.submissions)..where((t) => t.id.equals('c3'))).write(
        SubmissionsCompanion(capturedAt: Value(DateTime.utc(2020, 1, 1))));

    http.ok(
        batchPath,
        batchResponse(1, [
          accepted('c1', 's1'),
          accepted('c2', 's2'),
          accepted('c3', 's3'),
        ]));

    await push.drain();

    final records =
        (http.bodies.single['records'] as List).cast<Map<String, dynamic>>();
    expect(records.map((r) => r['client_uuid']), ['c1', 'c2', 'c3']);
    expect(records.map((r) => r['seq']), [1, 2, 3]);
  });

  test('a full outbox is split into batches of at most 200', () async {
    for (var i = 1; i <= 201; i++) {
      await queue('c$i', seq: i);
    }
    http.ok(
        batchPath,
        batchResponse(1, [
          for (var i = 1; i <= 200; i++) accepted('c$i', 's$i'),
        ]));
    http.ok(batchPath, batchResponse(2, [accepted('c201', 's201')]));

    final report = await push.drain();

    expect(report.batches, 2);
    expect((http.bodies[0]['records'] as List), hasLength(200));
    expect((http.bodies[1]['records'] as List), hasLength(1));
    // The second batch carries the next number — reusing one would ask the
    // server to replay the first batch's cached response.
    expect(http.bodies[1]['batch_no'], 2);
    expect(await db.select(db.outboxEntries).get(), isEmpty);
  });

  // ------------------------------------------------- interruption / idempotency

  test(
      'a batch whose fate is unknown is retransmitted under the SAME key, and '
      'the replayed response is applied once', () async {
    await queue('c1', seq: 1);

    // The request goes out and the process dies before the response lands.
    http.offline(batchPath);
    final first = await push.drain();
    expect(first.stopped, PushStop.unreachable);

    // The batch number is still on the row: this device knows a batch is in
    // flight and must not form a new one behind it.
    final parked = await db.select(db.outboxEntries).getSingle();
    expect(parked.batchNo, 1);

    // Next run: the server replays its original response byte-for-byte.
    http.ok(batchPath,
        batchResponse(1, [accepted('c1', 'server-1')], idMap: {'c1': 'server-1'}));
    await push.drain();

    expect(http.bodies.map((b) => b['batch_no']), [1, 1]);
    expect(http.bodies[0]['records'], http.bodies[1]['records']);
    final row = await db.select(db.submissions).getSingle();
    expect(row.state, SubmissionState.synced.name);
    expect(row.serverId, 'server-1');
    expect(await db.select(db.outboxEntries).get(), isEmpty);
    // Crucially: the counter did not advance, so no batch number was burned.
    expect(await db.kvGet(SyncKeys.batchCounter), '1');
  });

  test('a duplicate verdict is success, not an error', () async {
    // What the server says when a batch was committed and the device never
    // heard — the exact case P-QA-2 exists for.
    await queue('c1', seq: 1);
    http.ok(
        batchPath,
        batchResponse(1, [
          {
            'client_uuid': 'c1',
            'server_id': 'server-1',
            'status': 'duplicate',
            'reason': '',
            'errors': <dynamic>[],
          }
        ]));

    final report = await push.drain();

    expect(report.duplicates, 1);
    expect(report.rejected, 0);
    final row = await db.select(db.submissions).getSingle();
    expect(row.state, SubmissionState.synced.name);
    expect(row.serverId, 'server-1');
  });

  test('an in-flight batch blocks newer captures from jumping the queue',
      () async {
    await queue('c1', seq: 1);
    http.offline(batchPath);
    await push.drain();

    // A capture made while the first batch was stuck.
    await queue('c2', seq: 2);
    http.ok(batchPath, batchResponse(1, [accepted('c1', 's1')]));
    http.ok(batchPath, batchResponse(2, [accepted('c2', 's2')]));
    await push.drain();

    // Batch 1 was resent alone before c2 was allowed out.
    final resend = (http.bodies[1]['records'] as List).cast<Map<String, dynamic>>();
    expect(resend.map((r) => r['client_uuid']), ['c1']);
    final next = (http.bodies[2]['records'] as List).cast<Map<String, dynamic>>();
    expect(next.map((r) => r['client_uuid']), ['c2']);
  });

  // ------------------------------------------------------------- id mapping --

  test('id_map fills in server ids for earlier batches too (M-DATA-004)',
      () async {
    // An earlier capture whose response was lost: synced locally but with no
    // server id. The map on any later batch repairs it.
    await db.into(db.submissions).insert(SubmissionsCompanion.insert(
          id: 'old',
          toolCode: 'mob04_community',
          formVersion: 1,
          payloadJson: '{}',
          state: SubmissionState.synced.name,
          capturedAt: DateTime.utc(2026, 7, 25),
          seq: 1,
          updatedAt: DateTime.utc(2026, 7, 25),
        ));
    await queue('c2', seq: 2);
    http.ok(
        batchPath,
        batchResponse(1, [accepted('c2', 'server-2')],
            idMap: {'old': 'server-old', 'c2': 'server-2'}));

    await push.drain();

    final old =
        await (db.select(db.submissions)..where((t) => t.id.equals('old')))
            .getSingle();
    expect(old.serverId, 'server-old');
  });

  test('a community capture mirror follows its submission to synced', () async {
    await queue('c1', seq: 1);
    await db.into(db.communities).insert(CommunitiesCompanion.insert(
          id: 'c1',
          projectId: 'project-1',
          settlementName: 'Dawakin Kudu',
          payloadJson: '{}',
          syncState: SubmissionState.queued.name,
          capturedAt: DateTime.utc(2026, 7, 26),
        ));
    http.ok(batchPath, batchResponse(1, [accepted('c1', 'server-1')]));

    await push.drain();

    final community = await db.select(db.communities).getSingle();
    expect(community.syncState, SubmissionState.synced.name);

    // And its serverId is deliberately NOT stamped here. This line used to
    // assert `'server-1'`, pinning the defect: the id_map's values are
    // **Submission** ids, while `communities.serverId` means the **Community's**
    // — an id the server does not mint until a supervisor approves the capture.
    // Both are UUIDs, so the mismatch was invisible, and the row it produced
    // matched nothing the pull sent back: the community arrived a second time
    // and the settlement was listed twice, once "Waiting" and once "Sent".
    // `upsertFromServer` stamps the real one, matched on source_submission_id.
    expect(community.serverId, isNull);
    expect(
      (await db.select(db.submissions).getSingle()).serverId,
      'server-1',
      reason: 'the submission does take it — that is whose id it is',
    );
  });

  // -------------------------------------------------------------- rejections --

  /// Divergence reports written during the run just made.
  Future<List<String>> divergences() async {
    final entries = await DiagLog(db).recent();
    return [
      for (final e in entries)
        if (e.event == DiagEvent.crossCheckDivergence) e.detailJson ?? '',
    ];
  }

  test(
      'a rejection on a cross-check the device also implements is reported as a '
      'divergence, because the device should have caught it', () async {
    // The record is CLEAN by our engine — one household, four under 5, four
    // immunized — so a server refusing it on IMMUNIZED_EXCEEDS_U5 means the two
    // implementations of one rule disagree. That cost a worker a finished round,
    // and it is a bug in campaign_crosschecks.dart, not a message to forward.
    await queue('c1', seq: 1, toolCode: 'rep07_tally', payload: {
      'households': [
        {'n': 1, 'children_u5': 4, 'children_immunized': 4}
      ],
    });
    http.ok(
        batchPath,
        batchResponse(1, [
          {
            'client_uuid': 'c1',
            'status': 'rejected',
            'reason': 'refused',
            'errors': [
              {
                'code': 'IMMUNIZED_EXCEEDS_U5',
                'path': 'households/0/children_immunized',
                'message': 'Immunized cannot exceed children under 5.',
              }
            ],
          }
        ]));

    await push.drain();

    final reports = await divergences();
    expect(reports, hasLength(1),
        reason: 'a shared rule the device missed must be shouted about');
    expect(reports.single, contains('IMMUNIZED_EXCEEDS_U5'));
    expect(reports.single, contains('rep07_tally'));
    // The worker still gets the server's own sentence — the report is for
    // whoever fixes the drift, and changes nothing on the handset.
    final row = await db.select(db.submissions).getSingle();
    expect(row.state, SubmissionState.needsAttention.name);
  });

  test('a rejection the device WOULD have caught is agreement, not divergence',
      () async {
    // Same code, but this payload really does break the rule. The device would
    // have refused it too — the record was queued by an older build, or a
    // reviewer re-queued it — so there is nothing to report.
    await queue('c1', seq: 1, toolCode: 'rep07_tally', payload: {
      'households': [
        {'n': 23, 'children_u5': 4, 'children_immunized': 5}
      ],
    });
    http.ok(
        batchPath,
        batchResponse(1, [
          {
            'client_uuid': 'c1',
            'status': 'rejected',
            'reason': 'refused',
            'errors': [
              {
                'code': 'IMMUNIZED_EXCEEDS_U5',
                'path': 'households/0/children_immunized',
                'message': 'Immunized cannot exceed children under 5.',
              }
            ],
          }
        ]));

    await push.drain();
    expect(await divergences(), isEmpty);
  });

  test('a rejection on a rule only the server has is not a divergence',
      () async {
    // The device never claimed to check this one, so silence is correct: reporting
    // every server-only rule as drift would bury the reports that matter.
    await queue('c1', seq: 1, toolCode: 'rep07_tally', payload: {
      'households': [
        {'n': 1, 'children_u5': 1, 'children_immunized': 1}
      ],
    });
    http.ok(
        batchPath,
        batchResponse(1, [
          {
            'client_uuid': 'c1',
            'status': 'rejected',
            'reason': 'refused',
            'errors': [
              {
                'code': 'DIP_DAY_NOT_APPROVED',
                'path': 'dip_day',
                'message': 'That plan day is not approved.',
              }
            ],
          }
        ]));

    await push.drain();
    expect(await divergences(), isEmpty);
  });


  test(
      'a rejection WITH field errors becomes needs-attention, with the reason '
      'and detail kept for the worker', () async {
    await queue('c1', seq: 1);
    http.ok(
        batchPath,
        batchResponse(1, [
          {
            'client_uuid': 'c1',
            'server_id': null,
            'status': 'rejected',
            'reason': 'Immunized cannot exceed children under 5 in household 23.',
            'errors': [
              {
                'code': 'IMMUNIZED_EXCEEDS_U5',
                'path': 'households/22/children_immunized',
                'message': 'Immunized cannot exceed children under 5.',
              }
            ],
          }
        ]));

    final report = await push.drain();

    expect(report.rejected, 1);
    final row = await db.select(db.submissions).getSingle();
    expect(row.state, SubmissionState.needsAttention.name);
    expect(row.attentionCode, PushService.reasonCodeIngestRejected);
    expect(row.attentionReason, contains('household 23'));
    expect(row.attentionDetailJson, contains('IMMUNIZED_EXCEEDS_U5'));
    // Not retried: only an edit can fix this, so it leaves the queue.
    expect(await db.select(db.outboxEntries).get(), isEmpty);
  });

  test(
      'a rejection WITHOUT field errors is requeued behind a backoff, not '
      'blamed on the worker', () async {
    // "No published schema for mob04_community v1." — this instance has not
    // published the schema yet. Nothing the worker types can fix it, so the
    // capture waits instead of being marked as their problem.
    await queue('c1', seq: 1);
    http.ok(
        batchPath,
        batchResponse(1, [
          {
            'client_uuid': 'c1',
            'server_id': null,
            'status': 'rejected',
            'reason': 'No published schema for mob04_community v1.',
            'errors': <dynamic>[],
          }
        ]));

    final report = await push.drain();

    expect(report.requeued, 1);
    expect(report.rejected, 0);
    final row = await db.select(db.submissions).getSingle();
    expect(row.state, SubmissionState.queued.name);
    final outbox = await db.select(db.outboxEntries).getSingle();
    expect(outbox.attemptCount, 1);
    expect(outbox.nextAttemptAt, isNotNull);
    // The spent batch number is released so the retry is not answered by the
    // cached rejection.
    expect(outbox.batchNo, isNull);
  });

  test(
      'a per-record FORBIDDEN is terminal at once, and says what happened',
      () async {
    // An authorisation refusal is not a transient server problem, and must not
    // enter the backoff the test above describes. Left there it burns roughly
    // fifty minutes across six attempts and then tells the worker *the server*
    // could not take it — untrue, and unactionable. The record names a project
    // this user is not assigned to; waiting changes nothing.
    await queue('c1', seq: 1);
    http.ok(
        batchPath,
        batchResponse(1, [
          {
            'client_uuid': 'c1',
            'server_id': null,
            'status': 'rejected',
            'error_code': 'FORBIDDEN',
            'reason': 'You are not assigned to this project.',
            'errors': <dynamic>[],
          }
        ]));

    final report = await push.drain();

    expect(report.rejected, 1);
    expect(report.requeued, 0, reason: 'no backoff for a permanent refusal');
    final row = await db.select(db.submissions).getSingle();
    expect(row.state, SubmissionState.needsAttention.name);
    expect(row.attentionCode, PushService.reasonCodeProjectNotAssigned);
    expect(row.attentionReason, contains('not assigned'));
    // Off the queue, so it stops holding a batch number.
    expect(await db.select(db.outboxEntries).get(), isEmpty);
  });

  test('a refusal carried inside errors[] is recognised too', () async {
    // The batch contract puts a machine code on the result for some refusals
    // and inside an errors[] entry for others, and this device cannot make the
    // server pick one. Both shapes are read; anything unrecognised falls back
    // to the retry path rather than being guessed at.
    await queue('c1', seq: 1);
    http.ok(
        batchPath,
        batchResponse(1, [
          {
            'client_uuid': 'c1',
            'server_id': null,
            'status': 'rejected',
            'reason': 'Refused.',
            'errors': [
              {'code': 'PROJECT_NOT_ASSIGNED', 'message': 'Not your project'},
            ],
          }
        ]));

    await push.drain();

    final row = await db.select(db.submissions).getSingle();
    expect(row.attentionCode, PushService.reasonCodeProjectNotAssigned);
  });

  test('a record the server keeps refusing is eventually surfaced', () async {
    await queue('c1', seq: 1);
    final short = PushService(
      fakeApiClient(http),
      db,
      device,
      DiagLog(db),
      maxServerRejectRetries: 2,
      random: Random(1),
    );
    Map<String, dynamic> refusal(int batchNo) => batchResponse(batchNo, [
          {
            'client_uuid': 'c1',
            'server_id': null,
            'status': 'rejected',
            'reason': 'No published schema for mob04_community v1.',
            'errors': <dynamic>[],
          }
        ]);
    http.ok(batchPath, refusal(1));
    http.ok(batchPath, refusal(2));

    await short.drain();
    // Clear the backoff the way the passage of time would.
    await db.update(db.outboxEntries).write(
        const OutboxEntriesCompanion(nextAttemptAt: Value(null)));
    await short.drain();

    final row = await db.select(db.submissions).getSingle();
    expect(row.state, SubmissionState.needsAttention.name);
    expect(row.attentionCode, PushService.reasonCodeServerUnavailable);
    expect(await db.select(db.outboxEntries).get(), isEmpty);
  });

  test('a blank community is sent as null, so one row cannot poison a batch',
      () async {
    // `project` and `community` are UUIDField(allow_null=True) server-side, and
    // DRF refuses '' for a UUID — as a *serializer* error, which fails the whole
    // batch with a 400 rather than the one record. So a single blank field takes
    // every innocent capture riding with it into "Needs a fix".
    //
    // The blank is real and reachable: TrackerRows.communityId is NOT NULL, so
    // `_applyTrackerRows` stores '' for a row the inbox sent without a
    // community, and `saveDelta` copies it onto the submission it queues.
    await queue('c1', seq: 1);
    await (db.update(db.submissions)..where((t) => t.id.equals('c1')))
        .write(const SubmissionsCompanion(
      communityId: Value(''),
      projectId: Value('   '),
    ));
    http.ok(batchPath, batchResponse(1, [accepted('c1', 's1')]));

    await push.drain();

    final record =
        (http.bodies.last['records'] as List).single as Map<String, dynamic>;
    expect(record['community'], isNull);
    expect(record['project'], isNull);
  });

  test('a transport failure with no response is never blamed on the capture',
      () async {
    // The record actually lost on a handset, 2026-08-17:
    //
    //     push_batch_sent   {"batch_no":5,"records":1,"resent":true}
    //     push_batch_failed {"batch_no":5,"kind":"unknown","attempt":6}
    //     push_batch_failed {"batch_no":5,"surfaced":1}
    //
    // No `status` and no `error_code`, and no failed POST anywhere in the
    // instance's access log — the bytes never landed. Six attempts at a socket
    // that would not open were counted as six server rejections, and a MOB-09
    // needs assessment was taken off the outbox and shown to the worker as
    // "This could not be sent", with no reason, because a transport error
    // carries no message to show.
    await queue('c1', seq: 1);
    final short = PushService(
      fakeApiClient(http),
      db,
      device,
      DiagLog(db),
      maxServerRejectRetries: 2,
      random: Random(1),
    );
    for (var i = 0; i < 4; i++) {
      http.transportError(batchPath);
    }

    for (var i = 0; i < 4; i++) {
      await short.drain();
      await db.update(db.outboxEntries).write(
          const OutboxEntriesCompanion(nextAttemptAt: Value(null)));
    }

    // Well past the reject ceiling, and the capture is untouched.
    final row = await db.select(db.submissions).getSingle();
    expect(row.state, SubmissionState.queued.name,
        reason: 'a socket that will not open is weather, not a rejection');
    expect(row.attentionCode, isNull);
    expect(await db.select(db.outboxEntries).get(), hasLength(1),
        reason: 'the record must stay in the queue so it can still be sent');
  });

  test('a community reference is sent as the SERVER id, not the client uuid',
      () async {
    // The ordinary field workflow this used to break: map a community, then run
    // a needs assessment on it in the same visit, before either has synced. The
    // assessment stores whatever the picker offered — `serverId ?? id` — which
    // at that moment is the client uuid, and a stored answer is frozen.
    //
    // `workflow.services.create_submission` reads `data["community"]` and
    // assigns it straight to `community_id`, so a client uuid arrives as a
    // foreign key to a Community that does not exist and the record is refused
    // with UNKNOWN_REFERENCE — permanently, however often it is retried. Seen
    // on a handset 2026-08-17: the community was accepted and approved, and the
    // MOB-09 naming it was refused forever.
    await db.into(db.communities).insert(CommunitiesCompanion.insert(
          id: 'comm-local-uuid',
          serverId: const Value('comm-server-id'),
          projectId: 'p1',
          settlementName: 'Sadauki',
          payloadJson: '{}',
          syncState: SubmissionState.synced.name,
          capturedAt: DateTime.utc(2026, 8, 17),
        ));
    await queue('c1', seq: 1);
    await (db.update(db.submissions)..where((t) => t.id.equals('c1')))
        .write(const SubmissionsCompanion(
            communityId: Value('comm-local-uuid')));
    http.ok(batchPath, batchResponse(1, [accepted('c1', 's1')]));

    await push.drain();

    final record =
        (http.bodies.last['records'] as List).single as Map<String, dynamic>;
    expect(record['community'], 'comm-server-id');
  });

  test('a community with no server id yet is sent unchanged', () async {
    // Nothing better to offer. The refusal that follows is honest, and the
    // record stays re-sendable once the community lands.
    await db.into(db.communities).insert(CommunitiesCompanion.insert(
          id: 'comm-local-only',
          projectId: 'p1',
          settlementName: 'Just mapped',
          payloadJson: '{}',
          syncState: SubmissionState.queued.name,
          capturedAt: DateTime.utc(2026, 8, 17),
        ));
    await queue('c1', seq: 1);
    await (db.update(db.submissions)..where((t) => t.id.equals('c1')))
        .write(const SubmissionsCompanion(
            communityId: Value('comm-local-only')));
    http.ok(batchPath, batchResponse(1, [accepted('c1', 's1')]));

    await push.drain();

    final record =
        (http.bodies.last['records'] as List).single as Map<String, dynamic>;
    expect(record['community'], 'comm-local-only');
  });

  test('a capture that outran its dependency is requeued, not blamed',
      () async {
    // THE field sequence, and the reason this is a class of bug rather than one
    // bug: map a community, then assess it in the same visit, offline. Both
    // queue. On reconnect the community is accepted and the assessment naming
    // it is refused with UNKNOWN_REFERENCE, because the reference is still the
    // client uuid the picker had when there was nothing else to offer.
    //
    // The record is not wrong and the worker cannot fix it by editing. It
    // arrived ahead of its own dependency, and the dependency is on its way.
    await queue('c1', seq: 1);
    http.ok(
        batchPath,
        batchResponse(1, [
          {
            'client_uuid': 'c1',
            'server_id': null,
            'status': 'rejected',
            'reason': 'This record refers to a project or community that no '
                'longer exists on the server.',
            'errors': [
              {
                'code': 'UNKNOWN_REFERENCE',
                'path': 'project',
                'message': 'Unknown project or community reference.',
              }
            ],
          }
        ]));

    final report = await push.drain();

    expect(report.requeued, 1);
    expect(report.rejected, 0);
    final row = await db.select(db.submissions).getSingle();
    expect(row.state, SubmissionState.queued.name,
        reason: 'the dependency is on its way; this is not a fix for a worker');
    expect(row.attentionCode, isNull);
    expect(await db.select(db.outboxEntries).get(), hasLength(1));
  });

  test('a dependency that never arrives still reaches the worker', () async {
    // Bounded by the same ceiling as every other retry. A reference that is
    // genuinely dangling must not cycle forever in silence.
    await queue('c1', seq: 1);
    final short = PushService(
      fakeApiClient(http),
      db,
      device,
      DiagLog(db),
      maxServerRejectRetries: 2,
      random: Random(1),
    );
    Map<String, dynamic> refusal(int batchNo) => batchResponse(batchNo, [
          {
            'client_uuid': 'c1',
            'server_id': null,
            'status': 'rejected',
            'reason': 'Unknown reference.',
            'errors': [
              {'code': 'UNKNOWN_REFERENCE', 'path': 'community'}
            ],
          }
        ]);
    http.ok(batchPath, refusal(1));
    http.ok(batchPath, refusal(2));

    await short.drain();
    await db.update(db.outboxEntries).write(
        const OutboxEntriesCompanion(nextAttemptAt: Value(null)));
    await short.drain();

    final row = await db.select(db.submissions).getSingle();
    expect(row.state, SubmissionState.needsAttention.name);
    expect(await db.select(db.outboxEntries).get(), isEmpty);
  });

  test('a dead pooled connection is retried once on a fresh one', () async {
    // The handset case: ping fine, TCP 443 open, and the same capture sending
    // the instant the app was restarted — because a restart is the crudest way
    // of emptying Dart's connection pool. A socket kept alive across a radio
    // change is bound to an interface that is gone; it fails in milliseconds,
    // before any real attempt, and arrives as `unknown` with no response.
    //
    // Dart will not retry a POST itself, and is right not to in general. Here
    // the batch is idempotent by contract — `device_id + batch_no` against a
    // 7-day replay cache — which is exactly what makes one retry safe.
    await queue('c1', seq: 1);
    http.transportError(batchPath);
    http.ok(batchPath, batchResponse(1, [accepted('c1', 's1')]));

    final report = await push.drain();

    expect(report.accepted, 1, reason: 'the retry lands');
    expect(await db.select(db.outboxEntries).get(), isEmpty);
    // Same batch number both times: the retry is a retransmit, not a new batch,
    // so the server answers from its replay cache if it saw the first one.
    final sent = http.bodies.where((b) => b.containsKey('records')).toList();
    expect(sent, hasLength(2));
    expect(sent.first['batch_no'], sent.last['batch_no']);
  });

  test('a second failure is not retried again, it is reported', () async {
    // One extra round trip, never a loop. A genuinely unreachable server still
    // ends the run promptly.
    await queue('c1', seq: 1);
    http.transportError(batchPath);
    http.transportError(batchPath);

    final report = await push.drain();

    expect(report.stopped, PushStop.unreachable);
    final row = await db.select(db.submissions).getSingle();
    expect(row.state, SubmissionState.queued.name,
        reason: 'still weather, still not the capture\'s fault');
  });

  test('a whole-batch VALIDATION_ERROR is surfaced, never retried forever',
      () async {
    // Retrying identical bytes the server calls malformed would park the head
    // of the queue permanently and silently stop every later capture.
    await queue('c1', seq: 1);
    await queue('c2', seq: 2);
    http.fail(batchPath,
        status: 400,
        errorCode: 'VALIDATION_ERROR',
        message: 'A batch may carry at most 200 records.');

    final report = await push.drain();

    // `recordsRefused`, not `serverError`. The records are off the outbox and
    // waiting for a person, so a stop that means "we will try again" is a claim
    // this push cannot honour.
    expect(report.stopped, PushStop.recordsRefused);
    expect(report.rejected, 2);
    final rows = await db.select(db.submissions).get();
    expect(rows.every((r) => r.state == SubmissionState.needsAttention.name),
        isTrue);
    expect(rows.first.attentionCode, PushService.reasonCodeBatchRejected);
    expect(rows.first.attentionReason,
        'A batch may carry at most 200 records.');
    expect(await db.select(db.outboxEntries).get(), isEmpty);
  });

  test('a batch refused in DRF\'s own shape still tells the worker why',
      () async {
    // The handset case from 2026-08-17. The backend has no custom DRF exception
    // handler, so a serializer refusal never reaches the envelope — and the app
    // used to read only `message`, write '' onto the record, and leave a capture
    // in "Needs a fix" with a headline and nothing under it. The reason was in
    // the response the whole time.
    await queue('c1', seq: 1);
    http.raw(
      batchPath,
      status: 400,
      body: '{"records":[{"project":["Must be a valid UUID."]}]}',
    );

    final report = await push.drain();

    expect(report.stopped, PushStop.recordsRefused);
    final row = await db.select(db.submissions).getSingle();
    expect(row.state, SubmissionState.needsAttention.name);
    expect(row.attentionReason, isNotEmpty,
        reason: 'a record the worker must fix has to say what is wrong');
    expect(row.attentionReason, contains('project'));
    expect(row.attentionReason, contains('Must be a valid UUID.'));
  });

  // ---------------------------------------------------------------- failures --

  test('being offline costs nothing: no backoff, no state change, no blame',
      () async {
    await queue('c1', seq: 1);
    http.offline(batchPath);

    final report = await push.drain();

    expect(report.stopped, PushStop.unreachable);
    final row = await db.select(db.submissions).getSingle();
    expect(row.state, SubmissionState.queued.name);
    final outbox = await db.select(db.outboxEntries).getSingle();
    // No deferral: a worker who has just walked into signal should not be made
    // to wait out a penalty they did not earn.
    expect(outbox.nextAttemptAt, isNull);
    expect(outbox.attemptCount, 1);
  });

  test('a certificate failure defers but never rejects, however long it lasts',
      () async {
    // An expired or misissued certificate can persist for days — a weekend, a
    // renewal nobody noticed. The 500 path below eventually surfaces records so
    // the queue can move, and that reasoning must NOT reach here: these bytes
    // never left the handset, so there is nothing wrong with them to surface.
    // Rejecting a worker's captures because an administrator let a certificate
    // lapse would be the app losing work for a fault it can see and they cannot.
    await queue('c1', seq: 1);

    for (var attempt = 1;
        attempt <= push.maxServerRejectRetries + 3;
        attempt++) {
      http.badCertificate(batchPath);
      // Clear the backoff the previous attempt set, so the row stays eligible;
      // the deferral itself is asserted below.
      await (db.update(db.outboxEntries))
          .write(const OutboxEntriesCompanion(nextAttemptAt: Value(null)));

      final report = await push.drain();

      // Its own stop reason, not `unreachable`. Folding the two together put
      // "No signal — will send later" on the banner for a fault no amount of
      // walking or waiting can fix, which is the opposite of what a worker
      // should do about it (2026-08-10).
      expect(report.stopped, PushStop.blockedByCertificate);
      expect(report.rejected, 0);
      final row = await db.select(db.submissions).getSingle();
      expect(row.state, SubmissionState.queued.name,
          reason: 'attempt $attempt must leave the capture queued');
      final outbox = await db.select(db.outboxEntries).getSingle();
      // Deferred, unlike being offline: no retry can succeed until somebody
      // reissues the certificate, so a tight loop is battery spent on nothing.
      expect(outbox.nextAttemptAt, isNotNull);
      expect(outbox.batchNo, 1, reason: 'the replay keeps its key');
      expect(outbox.lastError, ApiErrorKind.certificate.name);
    }
  });

  test('a 500 defers the batch and keeps its key for the replay', () async {
    await queue('c1', seq: 1);
    http.fail(batchPath, status: 500, errorCode: 'INTERNAL_ERROR');

    final report = await push.drain();

    expect(report.stopped, PushStop.serverError);
    final outbox = await db.select(db.outboxEntries).getSingle();
    expect(outbox.nextAttemptAt, isNotNull);
    expect(outbox.batchNo, 1);
  });

  test('a record the server keeps 500-ing does NOT block the whole outbox',
      () async {
    // The Phase 5 "sync defect", found on a handset 2026-07-30: batch 1, one
    // record, thirteen attempts, HTTP 500 every time, backoff pinned at the
    // 30-minute ceiling — and two innocent captures queued behind it that could
    // never leave the device, because `_nextBatch` gives an in-flight batch
    // absolute priority. From the outside it is indistinguishable from "sync is
    // broken", which is exactly how it stayed unexplained for days.
    //
    // The malformed-batch path already reasoned about this ("must not become an
    // infinite loop over the head of the queue"); the reasoning was simply never
    // carried across to 500s, where the same thing happens more slowly.
    // The ORDER matters and is what the device did: the poison record is
    // batched and stamped alone, and the later capture arrives behind it. Queue
    // them together and they share one batch, which is a different (milder) bug
    // — the head-of-line block needs a batch already in flight.
    await queue('poison', seq: 1);
    http.fail(batchPath, status: 500, errorCode: 'INTERNAL_ERROR');
    await push.drain();
    await queue('innocent', seq: 2);

    // Drain repeatedly, clearing the backoff each time — which is all a real
    // device does by coming back later.
    for (var attempt = 0; attempt < 6; attempt++) {
      http.fail(batchPath, status: 500, errorCode: 'INTERNAL_ERROR');
      await push.drain();
      await db.update(db.outboxEntries).write(
          const OutboxEntriesCompanion(nextAttemptAt: Value(null)));
    }

    // The poison record is surfaced to the worker rather than retried forever,
    // with the code My Work already renders as undeliverable.
    final poison =
        await (db.select(db.submissions)..where((t) => t.id.equals('poison')))
            .getSingle();
    expect(poison.state, SubmissionState.needsAttention.name);
    expect(poison.attentionCode, PushService.reasonCodeServerUnavailable);
    expect(
      await (db.select(db.outboxEntries)
            ..where((t) => t.submissionId.equals('poison')))
          .getSingleOrNull(),
      isNull,
      reason: 'the head of the queue has to be released, not just flagged',
    );

    // And the queue moves: the innocent capture gets its own batch and sends.
    http.ok(batchPath,
        batchResponse(2, [accepted('innocent', 'srv-innocent')]));
    final after = await push.drain();
    expect(after.sent, 1);
    final innocent = await (db.select(db.submissions)
          ..where((t) => t.id.equals('innocent')))
        .getSingle();
    expect(innocent.state, SubmissionState.synced.name);
  });

  test('a deferred row is invisible until its backoff expires', () async {
    await queue('c1', seq: 1);
    await db.update(db.outboxEntries).write(OutboxEntriesCompanion(
          nextAttemptAt: Value(DateTime.now().add(const Duration(hours: 1))),
        ));

    final report = await push.drain();

    expect(report.stopped, PushStop.nothingEligible);
    expect(http.seen, isEmpty);
  });

  test('a device-binding rejection stops the run without blaming the capture',
      () async {
    await queue('c1', seq: 1);
    http.fail(batchPath, status: 403, errorCode: 'FORBIDDEN');

    final report = await push.drain();

    expect(report.stopped, PushStop.sessionUnusable);
    final row = await db.select(db.submissions).getSingle();
    expect(row.state, SubmissionState.queued.name);
    expect(row.attentionReason, isNull);
  });

  test('an envelope-level 403 does not block the outbox forever', () async {
    // `sessionUnusable` stops the drain, the batch keeps its number, and
    // `_nextBatch` gives an in-flight batch absolute priority. That is right
    // for an expired session — the next sign-in clears it. For a refusal that
    // is a property of the batch itself (a device binding that will never
    // match, a project this user will never hold again) it is a permanent
    // head-of-line block on the entire outbox: the same shape as the
    // 2026-07-30 incident, arriving through the one branch that had no
    // ceiling.
    await queue('c1', seq: 1);
    await queue('c2', seq: 2);
    final short = PushService(
      fakeApiClient(http),
      db,
      device,
      DiagLog(db),
      maxServerRejectRetries: 2,
      random: Random(1),
    );
    for (var i = 0; i < 3; i++) {
      http.fail(batchPath, status: 403, errorCode: 'FORBIDDEN');
    }

    for (var i = 0; i < 3; i++) {
      await short.drain();
      await db.update(db.outboxEntries).write(
          const OutboxEntriesCompanion(nextAttemptAt: Value(null)));
    }

    // The blocking batch is surfaced rather than retried without limit, so the
    // captures behind it can move.
    final surfaced = await (db.select(db.submissions)
          ..where((t) => t.state.equals(SubmissionState.needsAttention.name)))
        .get();
    expect(surfaced, isNotEmpty,
        reason: 'a 403 that never resolves must not park the queue silently');
  });

  // ------------------------------------------------------------ bookkeeping --

  test('clock skew is recorded but never used to correct a timestamp',
      () async {
    await queue('c1', seq: 1);
    final captured = (await db.select(db.submissions).getSingle()).capturedAt;
    http.ok(batchPath,
        batchResponse(1, [accepted('c1', 's1')], skew: 3600.5));

    await push.drain();

    expect(await db.kvGet(SyncKeys.lastClockSkewSeconds), '3600.5');
    final row = await db.select(db.submissions).getSingle();
    expect(row.capturedAt, captured);
  });

  test('an outbox row the response never mentions is released, not replayed',
      () async {
    // Defensive: a server that answers about one of two records must not leave
    // the other pinned to a spent batch number forever — batch 1's cached
    // response will never mention it, so replaying it could never resolve it.
    //
    // One batch per run, so what is asserted is the state immediately after
    // that batch is applied rather than after the drain has moved on.
    await queue('c1', seq: 1);
    await queue('c2', seq: 2);
    final single = PushService(
      fakeApiClient(http),
      db,
      device,
      DiagLog(db),
      maxBatchesPerRun: 1,
      random: Random(1),
    );
    http.ok(batchPath, batchResponse(1, [accepted('c1', 's1')]));

    await single.drain();

    final remaining = await db.select(db.outboxEntries).getSingle();
    expect(remaining.submissionId, 'c2');
    expect(remaining.batchNo, isNull);
  });

  test('pendingCount counts everything still on the device', () async {
    await queue('c1', seq: 1);
    await queue('c2', seq: 2);
    await db.update(db.outboxEntries).write(OutboxEntriesCompanion(
          nextAttemptAt: Value(DateTime.now().add(const Duration(hours: 1))),
        ));

    // Including rows inside a backoff window: the worker's question is "has my
    // work left this phone", not "is it eligible this second".
    expect(await push.pendingCount(), 2);
  });

  test('the run budget caps batches per run and leaves the rest queued',
      () async {
    for (var i = 1; i <= 3; i++) {
      await queue('c$i', seq: i);
    }
    final capped = PushService(
      fakeApiClient(http),
      db,
      device,
      DiagLog(db),
      maxRecordsPerBatch: 1,
      maxBatchesPerRun: 2,
      random: Random(1),
    );
    http.ok(batchPath, batchResponse(1, [accepted('c1', 's1')]));
    http.ok(batchPath, batchResponse(2, [accepted('c2', 's2')]));

    final report = await capped.drain();

    expect(report.batches, 2);
    final left = await db.select(db.outboxEntries).getSingle();
    expect(left.submissionId, 'c3');
  });

  test('every push writes a PII-free diagnostics trail', () async {
    await queue('c1', seq: 1, payload: const {'settlement_name': 'Dawakin Kudu'});
    http.ok(batchPath, batchResponse(1, [accepted('c1', 's1')]));

    await push.drain();

    final entries = await (db.select(db.diagEntries)
          ..orderBy([(t) => OrderingTerm.asc(t.id)]))
        .get();
    expect(entries.map((e) => e.event),
        containsAll([DiagEvent.pushBatchSent, DiagEvent.pushBatchApplied]));
    // The buffer must never carry captured content.
    final dump = entries.map((e) => e.detailJson ?? '').join();
    expect(dump, isNot(contains('Dawakin')));
  });
}
