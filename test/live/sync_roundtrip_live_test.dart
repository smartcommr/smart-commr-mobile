@Tags(['live'])
library;

import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_commr/core/constants/submission_state.dart';
import 'package:smart_commr/core/db/app_database.dart';
import 'package:smart_commr/core/diagnostics/diag_log.dart';
import 'package:smart_commr/core/network/api_client.dart';
import 'package:smart_commr/core/security/secret_store.dart';
import 'package:smart_commr/core/security/token_store.dart';
import 'package:smart_commr/core/services/device_identity_service.dart';
import 'package:smart_commr/core/sync/pull_service.dart';
import 'package:smart_commr/core/sync/push_service.dart';
import 'package:smart_commr/core/sync/sync_keys.dart';
import 'package:smart_commr/features/communities/data/community_repository.dart';
import 'package:uuid/uuid.dart';

/// BUILD_PLAN 5.8 — the sync engine against the **real backend**, not a fake.
///
/// Everything else in `test/` proves the client behaves as designed. This proves
/// the design matches the server, which is a different claim and the only one
/// that can be wrong in a way unit tests cannot see: a header the server ignores,
/// an idempotency key it derives differently, a rejection shape that does not
/// parse. Those bugs ship silently.
///
/// Skipped unless a live instance is named, so CI stays green offline:
///
///   COMMR_LIVE_BASE_URL=http://192.168.100.4:8000 \
///   COMMR_LIVE_EMAIL=worker@test.ng COMMR_LIVE_PASSWORD=FieldTest123 \
///   flutter test test/live --tags live
///
/// (From the emulator, `10.0.2.2:8000` reaches a *host* runserver rather than
/// docker-dev — use the Mac's LAN address. It moves between networks.)
void main() {
  final baseUrl = Platform.environment['COMMR_LIVE_BASE_URL'];
  final email = Platform.environment['COMMR_LIVE_EMAIL'] ?? 'worker@test.ng';
  final password =
      Platform.environment['COMMR_LIVE_PASSWORD'] ?? 'FieldTest123';

  if (baseUrl == null || baseUrl.isEmpty) {
    test('live sync round-trip (skipped: no COMMR_LIVE_BASE_URL)', () {},
        skip: 'set COMMR_LIVE_BASE_URL to run against docker-dev');
    return;
  }

  late AppDatabase db;
  late ApiClient api;
  late TokenStore tokens;
  late DeviceIdentityService device;
  late PushService push;
  late PullService pull;

  /// One device identity for the whole run, minted fresh each run: the server's
  /// replay cache is keyed on `device_id:batch_no` and lives for 7 days, so
  /// reusing an id across runs would have batch 1 answered by yesterday.
  final deviceId = 'live-test-${DateTime.now().millisecondsSinceEpoch}';

  /// One login for the whole run, too. The instance rate-limits `/auth/token`
  /// (429 after a handful), and six per-test logins trip it — which reads as a
  /// sync failure and is nothing of the kind.
  late String accessToken;

  /// Batch numbers are a shared, monotonic resource on the server side: two
  /// tests that both send batch 1 as the same device would have the second
  /// answered by the first's cached response. So they are allocated from one
  /// counter, and each test's local counter starts in its own block.
  var nextBatchBase = 0;

  Future<Map<String, dynamic>> serverGet(String path) async {
    final envelope = await api.getEnvelope(path);
    return {'data': envelope.data};
  }

  setUpAll(() async {
    final loginTokens = TokenStore(InMemorySecretStore());
    final loginApi = ApiClient(loginTokens, baseUrl: baseUrl);
    final (envelope, _) = await loginApi.postUnauthenticated(
      '/api/v1/auth/token',
      {'email': email, 'password': password, 'device_id': deviceId},
    );
    accessToken =
        (envelope.data as Map<String, dynamic>)['access'] as String;
  });

  setUp(() async {
    db = AppDatabase.forTesting();
    tokens = TokenStore(InMemorySecretStore())..setAccess(accessToken);
    api = ApiClient(tokens, baseUrl: baseUrl);
    device = DeviceIdentityService(db);
    await db.kvPut(DeviceIdentityService.deviceIdKey, deviceId);

    nextBatchBase += 100;
    await db.kvPut(SyncKeys.batchCounter, '$nextBatchBase');

    final diag = DiagLog(db);
    push = PushService(api, db, device, diag);
    pull = PullService(api, db, CommunityRepository(db), diag);
  });

  tearDown(() => db.close());

  /// A batch number outside any engine-allocated block, for the hand-rolled
  /// pushes below.
  int probeBatchNo() => nextBatchBase + 50;

  /// Queues a stakeholder capture — chosen because its published payload is
  /// small and stable (it is what the backend's own `fake_device` sends), so
  /// this test exercises the transport rather than a schema.
  Future<String> queueStakeholder(String communityId, int seq) async {
    final id = const Uuid().v7();
    final now = DateTime.now().toUtc();
    await db.into(db.submissions).insert(SubmissionsCompanion.insert(
          id: id,
          toolCode: 'mob05_stakeholder',
          formVersion: 1,
          communityId: Value(communityId),
          payloadJson: jsonEncode({
            'community': communityId,
            'name': 'Live Test Stakeholder $seq',
            'role_in_community': 'Community leader',
            'influence_level': 'high',
            'interest_level': seq.isEven ? 'high' : 'low',
            'reason': 'Holds decision-making authority in the community.',
            'engagement_strategy': ['meetings'],
          }),
          state: SubmissionState.queued.name,
          capturedAt: now,
          seq: seq,
          updatedAt: now,
        ));
    await db.into(db.outboxEntries).insert(
        OutboxEntriesCompanion.insert(submissionId: id, queuedAt: now));
    return id;
  }

  /// Asks the server, authoritatively, "which of these client_uuids do you
  /// already have, and under what ids?" — by pushing them again under a fresh
  /// batch number. A `duplicate` verdict means the record is stored exactly
  /// once for this `(device_id, client_uuid)`; the `server_id` that comes back
  /// is the one it is stored under.
  ///
  /// This is the verification channel a *device* actually has. `/review/` is
  /// 403 for a field worker by design, and the typed stakeholder rows only
  /// materialize when a supervisor approves — so a freshly synced capture is
  /// invisible everywhere except here. Which is fine: the batch protocol is
  /// what this test is about.
  Future<Map<String, String>> serverVerdictFor(
    Iterable<Submission> rows, {
    required int batchNo,
  }) async {
    final envelope = await api.postEnvelope(
      '/api/v1/sync/batch',
      {
        'device_id': deviceId,
        'batch_no': batchNo,
        'records': [
          for (final row in rows)
            {
              'client_uuid': row.id,
              'tool_code': row.toolCode,
              'form_version': row.formVersion,
              'payload': jsonDecode(row.payloadJson),
              'community': row.communityId,
              'captured_at': row.capturedAt.toUtc().toIso8601String(),
              'seq': row.seq,
            },
        ],
      },
      headers: {'Idempotency-Key': '$deviceId:$batchNo'},
    );
    final results =
        ((envelope.data as Map<String, dynamic>)['results'] as List)
            .cast<Map<String, dynamic>>();
    return {
      for (final result in results)
        result['client_uuid'] as String: result['status'] as String,
    };
  }

  Future<String> firstCommunityId() async {
    final projects =
        (await serverGet('/api/v1/projects/'))['data'] as List<dynamic>;
    for (final project in projects.cast<Map<String, dynamic>>()) {
      final communities = (await serverGet(
              '/api/v1/projects/${project['id']}/communities'))['data']
          as List<dynamic>;
      if (communities.isNotEmpty) {
        return (communities.first as Map<String, dynamic>)['id'] as String;
      }
    }
    fail('the instance has no communities — run seed_demo first');
  }

  test('the three pull streams apply against the real server', () async {
    await pull.pullSchemas();
    await pull.pullReference();
    await pull.pullProjects();
    await pull.pullInbox();

    // Schemas: the real published documents, which is what the renderer needs.
    expect(await db.select(db.formSchemas).get(), isNotEmpty);
    // Reference: the geo mirrors with server entity ids (schema v2's whole
    // point — a reference answer travels as an id, not a code).
    final states = await db.select(db.refStates).get();
    expect(states, isNotEmpty);
    expect(states.first.id, isNotNull);
    expect(await db.select(db.refProjects).get(), isNotEmpty);
    // Every stream left a cursor behind, atomically with its data.
    final cursors = await db.select(db.syncCursors).get();
    expect(cursors.map((c) => c.stream),
        containsAll(['schemas', 'reference', 'inbox']));
  });

  test('a queued capture reaches the server and comes back synced', () async {
    final communityId = await firstCommunityId();
    final id = await queueStakeholder(communityId, 1);

    final report = await push.drain();

    expect(report.accepted, 1, reason: 'the real server accepted it');
    final row = await (db.select(db.submissions)..where((t) => t.id.equals(id)))
        .getSingle();
    expect(row.state, SubmissionState.synced.name);
    expect(row.serverId, isNotNull);

    // And the server agrees it already has it, exactly once.
    final verdict = await serverVerdictFor([row], batchNo: probeBatchNo());
    expect(verdict[row.id], 'duplicate');
  });

  test(
      'a retransmitted batch replays the original response and writes nothing '
      'new (P-QA-2)', () async {
    final communityId = await firstCommunityId();
    await queueStakeholder(communityId, 1);
    await queueStakeholder(communityId, 2);

    // Send the batch exactly as the engine would.
    final records = [
      for (final row in await db.select(db.submissions).get())
        {
          'client_uuid': row.id,
          'tool_code': row.toolCode,
          'form_version': row.formVersion,
          'payload': jsonDecode(row.payloadJson),
          'community': row.communityId,
          'captured_at': row.capturedAt.toUtc().toIso8601String(),
          'seq': row.seq,
        },
    ];
    final batchNo = nextBatchBase + 1;
    final body = {
      'device_id': deviceId,
      'batch_no': batchNo,
      'records': records,
    };

    final first = await api.postEnvelope('/api/v1/sync/batch', body,
        headers: {'Idempotency-Key': '$deviceId:$batchNo'});
    final second = await api.postEnvelope('/api/v1/sync/batch', body,
        headers: {'Idempotency-Key': '$deviceId:$batchNo'});

    // **Value**-identical, field for field — deliberately not byte-identical.
    //
    // The contract says "replays the original response byte-for-byte", and
    // that wording turns out to be stronger than the server can deliver: the
    // cache is a `jsonb` column, and Postgres does not preserve key order in
    // jsonb, so the replay comes back with its keys rearranged. Verified
    // against docker-dev on 2026-07-26 — the first response arrives ordered
    // `batch_no, received_at, results, id_map, clock_skew_seconds`, the replay
    // ordered `id_map, results, batch_no, received_at, clock_skew_seconds`.
    //
    // Which is fine, and the guarantee that actually matters is untouched:
    // every value — including each per-record `server_id` and the server's
    // `received_at` — is the original. A client parses JSON, so key order was
    // never load-bearing. Raised with the backend as a wording fix, not a bug
    // (see the Phase 5 note in BUILD_PLAN).
    expect(_canonical(second.data), _canonical(first.data));
    expect(second.message, first.message);
    // Including received_at: a replay must not restamp itself, or a device
    // cannot tell a cached answer from a second ingest.
    expect((second.data as Map)['received_at'],
        (first.data as Map)['received_at']);

    final results = (first.data as Map<String, dynamic>)['results'] as List;
    expect(results, hasLength(2));
    expect(results.map((r) => (r as Map)['status']),
        everyElement(anyOf('accepted', 'duplicate')));

    // Two records landed, not four: two distinct ids, and the server reports
    // both as already-held when asked again under a fresh batch number.
    final serverIds = results
        .cast<Map<String, dynamic>>()
        .map((r) => r['server_id'])
        .whereType<String>()
        .toSet();
    expect(serverIds, hasLength(2));

    final verdict = await serverVerdictFor(
        await db.select(db.submissions).get(), batchNo: probeBatchNo());
    expect(verdict.values, everyElement('duplicate'));
  });

  test(
      'a kill between send and apply produces neither loss nor a duplicate',
      () async {
    // The dangerous moment, reproduced faithfully. A process death leaves the
    // batch number stamped on the outbox rows and the submissions still queued
    // — that DB state *is* what a kill leaves behind, so it is what this sets
    // up, and then the engine is asked to recover from it.
    final communityId = await firstCommunityId();
    final id = await queueStakeholder(communityId, 1);

    await push.drain();
    final synced =
        await (db.select(db.submissions)..where((t) => t.id.equals(id)))
            .getSingle();
    expect(synced.state, SubmissionState.synced.name);
    final serverId = synced.serverId;

    // Rewind the device to "sent, fate unknown".
    await (db.update(db.submissions)..where((t) => t.id.equals(id)))
        .write(SubmissionsCompanion(
      state: Value(SubmissionState.queued.name),
      serverId: const Value(null),
    ));
    // The batch number the drain actually used — that is what the server has
    // cached, and resending under any other number would be a fresh ingest.
    final usedBatchNo =
        int.parse((await db.kvGet(SyncKeys.batchCounter))!);
    await db.into(db.outboxEntries).insert(OutboxEntriesCompanion.insert(
          submissionId: id,
          batchNo: Value(usedBatchNo),
          queuedAt: DateTime.now().toUtc(),
        ));

    final recovery = await push.drain();

    // The replay resolved it, and the server id is the *same* one.
    expect(recovery.sent, 1);
    final after = await (db.select(db.submissions)..where((t) => t.id.equals(id)))
        .getSingle();
    expect(after.state, SubmissionState.synced.name);
    expect(after.serverId, serverId, reason: 'the same record, not a new one');

    // One record on the server, not two: it answers `duplicate` for this
    // client_uuid, which is only true if it is stored exactly once.
    final verdict = await serverVerdictFor([after], batchNo: probeBatchNo());
    expect(verdict[after.id], 'duplicate');
  });

  test('a tool this instance has not published is requeued, not blamed on the '
      'worker', () async {
    // The real "schema unknown" path: the server rejects per-record with a
    // reason and an empty errors[], because nothing about the payload is wrong
    // — this instance simply has no published schema for it. An edit cannot
    // fix that, so the capture must wait rather than become the worker's
    // problem (BUILD_PLAN 5.8 "schema-unknown requeue").
    final id = const Uuid().v7();
    final now = DateTime.now().toUtc();
    await db.into(db.submissions).insert(SubmissionsCompanion.insert(
          id: id,
          toolCode: 'mob99_not_a_real_tool',
          formVersion: 1,
          payloadJson: '{}',
          state: SubmissionState.queued.name,
          capturedAt: now,
          seq: 1,
          updatedAt: now,
        ));
    await db.into(db.outboxEntries).insert(
        OutboxEntriesCompanion.insert(submissionId: id, queuedAt: now));

    final report = await push.drain();

    expect(report.requeued, 1);
    expect(report.rejected, 0);
    final row = await (db.select(db.submissions)..where((t) => t.id.equals(id)))
        .getSingle();
    expect(row.state, SubmissionState.queued.name);
    final outbox = await db.select(db.outboxEntries).getSingle();
    expect(outbox.nextAttemptAt, isNotNull, reason: 'waiting, not discarded');
    expect(outbox.lastError, contains('No published schema'));
  });

  test('the phase DoD: three days offline, two kills, then exactly n on the '
      'server', () async {
    // The compressed version of the Definition of Done. n captures made with
    // no route to the server, two process deaths along the way, one reconnect
    // — and the server ends up with exactly n records and the device's states
    // converge.
    const n = 7;
    final communityId = await firstCommunityId();
    final ids = <String>[];
    for (var seq = 1; seq <= n; seq++) {
      ids.add(await queueStakeholder(communityId, seq));
    }

    // Three days offline: the client points at a host that is not there.
    final offlineApi = ApiClient(tokens, baseUrl: 'http://127.0.0.1:1');
    offlineApi.dio.options.connectTimeout = const Duration(seconds: 1);
    final offlinePush =
        PushService(offlineApi, db, device, DiagLog(db), maxRecordsPerBatch: 3);
    for (var day = 0; day < 3; day++) {
      final report = await offlinePush.drain();
      expect(report.sent, 0);
      expect(report.stopped, PushStop.unreachable);
    }
    // Nothing was lost and nothing was blamed.
    expect(await db.select(db.outboxEntries).get(), hasLength(n));
    final offlineRows = await db.select(db.submissions).get();
    expect(
      offlineRows.every((r) => r.state == SubmissionState.queued.name),
      isTrue,
    );

    // Reconnect, in small batches, with a process death between each.
    final drained = <int>[];
    for (var attempt = 0; attempt < 6; attempt++) {
      // "Two process kills": each iteration builds a *new* PushService over the
      // same database, which is exactly what a relaunch does — no in-memory
      // state carries over, only what was committed.
      final fresh =
          PushService(api, db, device, DiagLog(db), maxRecordsPerBatch: 3,
              maxBatchesPerRun: 1);
      final report = await fresh.drain();
      drained.add(report.sent);
      if (report.stopped == PushStop.nothingEligible) break;
    }

    expect(drained.reduce((a, b) => a + b), n);
    expect(await db.select(db.outboxEntries).get(), isEmpty,
        reason: 'the queue converged');
    final finalRows = await db.select(db.submissions).get();
    expect(
      finalRows.every((r) => r.state == SubmissionState.synced.name),
      isTrue,
      reason: 'every device state converged on synced',
    );
    expect(finalRows.every((r) => r.serverId != null), isTrue);

    // Exactly n on the server — the claim the whole phase is about. n distinct
    // server ids locally, and the server itself reporting all n as records it
    // already holds.
    final serverIds = finalRows.map((r) => r.serverId).toSet();
    expect(serverIds, hasLength(n));

    final verdict = await serverVerdictFor(finalRows, batchNo: probeBatchNo());
    expect(verdict.values, everyElement('duplicate'));
    expect(verdict.keys.toSet(), ids.toSet());
  });
}

/// Deep-sorted JSON, so two structures compare by value regardless of the key
/// order a `jsonb` round trip happens to hand back.
String _canonical(Object? value) => jsonEncode(_sorted(value));

Object? _sorted(Object? value) {
  if (value is Map) {
    final keys = value.keys.map((k) => k.toString()).toList()..sort();
    return {for (final key in keys) key: _sorted(value[key])};
  }
  if (value is List) return value.map(_sorted).toList();
  return value;
}
