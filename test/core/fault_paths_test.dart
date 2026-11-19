import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:smart_commr/core/constants/submission_state.dart';
import 'package:smart_commr/core/data/project_repository.dart';
import 'package:smart_commr/core/db/app_database.dart';
import 'package:smart_commr/core/diagnostics/diag_log.dart';
import 'package:smart_commr/core/network/api_client.dart';
import 'package:smart_commr/core/security/pin_service.dart';
import 'package:smart_commr/core/security/secret_store.dart';
import 'package:smart_commr/core/security/session_vault.dart';
import 'package:smart_commr/core/security/token_store.dart';
import 'package:smart_commr/core/services/device_identity_service.dart';
import 'package:smart_commr/core/sync/network_service.dart';
import 'package:smart_commr/core/sync/pull_service.dart';
import 'package:smart_commr/core/sync/push_service.dart';
import 'package:smart_commr/core/sync/sync_engine.dart';
import 'package:smart_commr/core/sync/sync_keys.dart';
import 'package:smart_commr/core/sync/wipe_service.dart';
import 'package:smart_commr/features/communities/data/community_repository.dart';



import '../../tool/fault_server/fault_server.dart';
import '../helpers/fakes.dart';

/// The failure paths, over a real socket (BUILD_PLAN 2.7 + 5.8).
///
/// Everything in `push_service_test.dart` and `pull_service_test.dart` scripts
/// the transport, which is the right tool for "does the client react
/// correctly". It cannot tell you whether dio classifies a hung socket as a
/// timeout, whether the 401 → refresh → retry cycle survives a real
/// round trip with a real cookie, or whether a wipe instruction travels all the
/// way from an inbox response to a destroyed database. Those need a server.
///
/// `test/live/` needs the real one, and is skipped without docker-dev running.
/// This file needs a server that **fails on demand**, which no real instance
/// will do, so it runs one in-process — and therefore runs in CI, on a laptop,
/// on a plane, every time.
void main() {
  late FaultServer server;
  late AppDatabase db;
  late TokenStore tokens;
  late ApiClient api;
  late DeviceIdentityService device;
  late PushService push;

  const deviceId = 'handset-FAULT';
  const batchCall = 'POST /api/v1/sync/batch';
  const refreshCall = 'POST /api/v1/auth/refresh';

  setUp(() async {
    server = await FaultServer.start();
    db = AppDatabase.forTesting();
    tokens = TokenStore(InMemorySecretStore())..setAccess('access-boot');
    api = ApiClient(tokens, baseUrl: server.baseUrl.toString());
    device = DeviceIdentityService(db);
    push = PushService(api, db, device, DiagLog(db));
    await db.kvPut(DeviceIdentityService.deviceIdKey, deviceId);
  });

  tearDown(() async {
    await server.stop();
    await db.close();
  });

  /// Queues a capture the way `DraftRepository.submit` does.
  Future<String> queue(String id, {int seq = 1}) async {
    final now = DateTime.utc(2026, 7, 27, 9, seq);
    await db.into(db.submissions).insert(SubmissionsCompanion.insert(
          id: id,
          toolCode: 'mob04_community',
          formVersion: 1,
          projectId: const Value('project-1'),
          payloadJson: jsonEncode({'settlement_name': 'Dawakin Kudu'}),
          state: SubmissionState.queued.name,
          capturedAt: now,
          seq: seq,
          updatedAt: now,
        ));
    await db.into(db.outboxEntries).insert(
        OutboxEntriesCompanion.insert(submissionId: id, queuedAt: now));
    return id;
  }

  Future<Submission> submission(String id) =>
      (db.select(db.submissions)..where((t) => t.id.equals(id))).getSingle();

  Future<OutboxEntry> outbox(String id) =>
      (db.select(db.outboxEntries)..where((t) => t.submissionId.equals(id)))
          .getSingle();

  /// A second service over the same database, with its clock moved past any
  /// backoff — which is what a relaunch an hour later is, and the only way to
  /// observe the retry without sleeping through the real delay.
  PushService relaunch({Duration after = const Duration(hours: 1)}) =>
      PushService(api, db, device, DiagLog(db),
          now: () => DateTime.now().add(after));

  // ------------------------------------------------------- hung connection --

  test('a hung socket leaves the capture queued, unblamed, and replayable',
      () async {
    // Distinct from "no route to host", and the client must not conflate them:
    // this request *was* delivered, so its fate is genuinely unknown and the
    // batch number has to survive for the retransmit to be a replay.
    api.dio.options
      ..connectTimeout = const Duration(milliseconds: 400)
      ..receiveTimeout = const Duration(milliseconds: 400);
    server.timeoutHold = const Duration(seconds: 3);
    server.inject(Fault.timeout);
    final id = await queue('c1');

    final report = await push.drain();

    expect(report.stopped, PushStop.unreachable);
    expect(report.sent, 0);
    expect((await submission(id)).state, SubmissionState.queued.name);

    final row = await outbox(id);
    expect(row.lastError, 'timeout',
        reason: 'a delivered-but-unanswered request is classified as a '
            'timeout, not as having no route — the two are only the same '
            'from the outside');
    expect(row.batchNo, isNotNull,
        reason: 'the handle the retransmit needs to be a replay, not a resend');
    expect(row.nextAttemptAt, isNull,
        reason: 'no backoff for being unreachable — walking into signal '
            'must not then mean waiting');
    expect(server.storedCount, 0);
    expect(server.callsTo(batchCall), 1, reason: 'it did reach the server');
  });

  // ------------------------------------------------------------ server 500 --

  test('a 500 defers the batch, and the retry sends the same number once',
      () async {
    server.inject(Fault.serverError);
    final id = await queue('c1');

    final first = await push.drain();

    expect(first.stopped, PushStop.serverError);
    expect((await submission(id)).state, SubmissionState.queued.name,
        reason: 'a server fault is never the capture\'s fault');
    final deferred = await outbox(id);
    expect(deferred.nextAttemptAt, isNotNull, reason: 'backoff is armed');
    final batchNo = deferred.batchNo;
    expect(batchNo, isNotNull);

    final second = await relaunch().drain();

    expect(second.accepted, 1);
    expect((await submission(id)).state, SubmissionState.synced.name);
    expect(await db.select(db.outboxEntries).get(), isEmpty);
    // Two requests, one record: the second carried the first's batch number,
    // and the number is what makes a retry safe.
    expect(server.callsTo(batchCall), 2);
    expect(server.storedCount, 1);
  });

  // --------------------------------------------------- token expired mid-push --

  test('an access token that expires mid-push refreshes once and retries once',
      () async {
    // BUILD_PLAN 2.6's "silent refresh at reconnect", which was deferred to the
    // Phase 5 triggers. A worker who has been offline for a day comes back to
    // an expired access token, and the only correct outcome is that they never
    // find out.
    await tokens.setRefreshToken('refresh-seed');
    server.inject(Fault.shortTtlToken);
    final id = await queue('c1');

    final report = await push.drain();

    expect(report.accepted, 1, reason: 'the worker saw a successful send');
    expect((await submission(id)).state, SubmissionState.synced.name);
    expect((await submission(id)).serverId, isNotNull);

    expect(server.callsTo(refreshCall), 1, reason: 'single-flight refresh');
    expect(server.callsTo(batchCall), 2, reason: 'the 401, then the retry');
    expect(server.storedCount, 1,
        reason: 'the rejected attempt never reached ingest');
    // The rotated refresh cookie was taken from Set-Cookie and kept, or the
    // next refresh would present a dead token.
    expect(await tokens.refreshToken(), isNot('refresh-seed'));
  });

  test('a refresh that fails leaves the capture queued and blames no one',
      () async {
    // No refresh token at all: the interceptor cannot recover, and the run has
    // to end as "sign in again when you can" — with the capture untouched
    // (AC-M-SYS-004-A: an expired session never costs a worker their work).
    server.inject(Fault.shortTtlToken);
    final id = await queue('c1');

    final report = await push.drain();

    expect(report.stopped, PushStop.sessionUnusable);
    expect((await submission(id)).state, SubmissionState.queued.name);
    expect(await db.select(db.outboxEntries).get(), hasLength(1));
    expect(server.storedCount, 0);
  });

  // ------------------------------------------------------- unpublished tool --

  test('a tool this instance has not published is requeued, never blamed',
      () async {
    // The server rejects per record with a reason and an **empty** errors[]:
    // nothing is wrong with the payload, the instance simply has no schema for
    // it. No edit can fix that, so the capture waits instead of landing in a
    // worker's Needs-attention list as their problem to solve.
    server.inject(Fault.unknownSchema);
    final id = await queue('c1');

    final report = await push.drain();

    expect(report.requeued, 1);
    expect(report.rejected, 0);
    expect((await submission(id)).state, SubmissionState.queued.name);

    final row = await outbox(id);
    expect(row.nextAttemptAt, isNotNull, reason: 'waiting, not discarded');
    expect(row.lastError, contains('No published schema'));
    expect(row.batchNo, isNull,
        reason: 'the spent number is released — replaying it would only '
            'replay the refusal');

    // And it goes on its own once the instance publishes the tool.
    final later = await relaunch().drain();
    expect(later.accepted, 1);
    expect((await submission(id)).state, SubmissionState.synced.name);
  });

  // ----------------------------------------------------------------- replay --

  test('a retransmitted batch replays the original response byte for byte',
      () async {
    // P-QA-2 as written. The **live** test has to settle for value-identical,
    // because the real server caches in a jsonb column and Postgres does not
    // preserve key order through it. Here the guarantee can be checked as the
    // contract states it, which is worth doing once somewhere.
    await queue('c1', seq: 1);
    await queue('c2', seq: 2);
    final records = [
      for (final row in await db.select(db.submissions).get())
        {
          'client_uuid': row.id,
          'tool_code': row.toolCode,
          'form_version': row.formVersion,
          'payload': jsonDecode(row.payloadJson),
          'captured_at': row.capturedAt.toUtc().toIso8601String(),
          'seq': row.seq,
        },
    ];
    final body = {'device_id': deviceId, 'batch_no': 1, 'records': records};
    const key = {'Idempotency-Key': '$deviceId:1'};

    final first = await api.postEnvelope('/api/v1/sync/batch', body,
        headers: key);
    final second = await api.postEnvelope('/api/v1/sync/batch', body,
        headers: key);

    expect(jsonEncode(second.data), jsonEncode(first.data));
    expect(server.storedCount, 2, reason: 'two records, not four');
  });

  // ------------------------------------------------------------------- wipe --

  test('a wipe instruction on the inbox is carried out and announced',
      () async {
    // The only Phase 5 path with no other way to test it end to end: a real
    // instance will not order a handset destroyed because a test asked.
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final secrets = InMemorySecretStore();
    final diag = DiagLog(db);
    final pins = PinService(secrets, iterations: 1);
    await pins.setPin('4321');
    await tokens.setRefreshToken('refresh-seed');
    final wipe = WipeService(
      prefs: prefs,
      db: db,
      tokens: tokens,
      vault: SessionVault(secrets, directory: Directory.systemTemp.create),
      pins: pins,
      diag: diag,
    );

    var wiped = 0;
    final engine = DefaultSyncEngine(
      push: push,
      pull: PullService(api, db, CommunityRepository(db), diag),
      network: NetworkService(FakeConnectivity(online: true), api),
      db: db,
      diag: diag,
      wipe: wipe,
      onWiped: () => wiped++,
    );
    addTearDown(engine.dispose);

    await queue('c1');
    server.inject(Fault.wipe);

    await engine.syncNow();

    expect(engine.state.lastOutcome, SyncOutcome.wiped);
    expect(wiped, 1);
    expect(wipe.isPending, isTrue,
        reason: 'boot finishes the destructive half');
    expect(await db.select(db.submissions).get(), isEmpty);
    expect(await db.kvGet(DeviceIdentityService.deviceIdKey), isNull);
    expect(await pins.isSet(), isFalse);
    expect(await tokens.refreshToken(), anyOf(isNull, isEmpty));
  });

  // ------------------------------------------------------- the mock itself --

  test('a backend with no projects key leaves the assigned set untouched',
      () async {
    // The fleet-wide failure this whole distinction exists to prevent. An older
    // backend sends no `projects` key at all; read as an empty list — which is
    // what the idiom used for every other field on this endpoint would do — it
    // un-assigns every handset at the next sync. The symptom is blank lists
    // everywhere with no error, which is indistinguishable from an app that
    // simply has no data.
    final pull = PullService(api, db, CommunityRepository(db), DiagLog(db));
    final projects = ProjectRepository(db);
    server.inject(Fault.legacyProjects, times: faultAlways);

    await pull.pullAll();

    // Fell back to GET /projects/, and the scope is still *unknown* — never
    // told, which is not the same as told nothing.
    expect(await db.select(db.refProjects).get(), hasLength(1));
    expect((await projects.scope()).isKnown, isFalse);
    expect(await db.kvGet(SyncKeys.assignedProjectsSource), isNull);
  });

  test('a user assigned to nothing is a real state, and deletes nothing',
      () async {
    final pull = PullService(api, db, CommunityRepository(db), DiagLog(db));
    final projects = ProjectRepository(db);

    // Start from a device that has been working normally.
    await pull.pullAll();
    expect((await projects.scope()).ids, isNotEmpty);

    // Now every assignment is revoked.
    server.inject(Fault.noProjectsAssigned, times: faultAlways);
    await pull.pullAll();

    final scope = await projects.scope();
    expect(scope.isKnown, isTrue);
    expect(scope.isEmpty, isTrue);
    // The project row survives so historical work can still name it, and an
    // empty set hides nothing that is already on the device.
    expect(await db.select(db.refProjects).get(), hasLength(1));
    expect(scope.visible('project-1'), isTrue);
  });

  test('the streams this server serves apply end to end', () async {
    // Not a test of the client so much as a guard on the mock: a fault server
    // whose happy path has quietly stopped resembling the contract makes every
    // test above prove nothing. If this breaks, fix the mock, not the client.
    final pull = PullService(api, db, CommunityRepository(db), DiagLog(db));

    final report = await pull.pullAll();

    expect(report.schemas, 1);
    expect(await db.select(db.formSchemas).get(), isNotEmpty);
    expect(await db.select(db.refStates).get(), isNotEmpty);
    expect(await db.select(db.refWards).get(), isNotEmpty);
    expect(await db.select(db.refProjects).get(), hasLength(1));

    final cursors = await db.select(db.syncCursors).get();
    expect(cursors.map((c) => c.stream),
        containsAll(['schemas', 'reference', 'inbox']));

    // Second pull: every stream is current and nothing is re-applied.
    final again = await pull.pullAll();
    expect(again.schemas, 0);
    expect(again.referenceItems, 0);
  });
}
