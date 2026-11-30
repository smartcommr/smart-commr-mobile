import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:smart_commr/core/constants/submission_state.dart';
import 'package:smart_commr/core/db/app_database.dart';
import 'package:smart_commr/core/diagnostics/diag_log.dart';
import 'package:smart_commr/core/media/attendance_sheet_queue.dart';
import 'package:smart_commr/core/media/attendance_sheet_uploader.dart';
import 'package:smart_commr/core/media/media_budget.dart';
import 'package:smart_commr/core/media/media_vault.dart';
import 'package:smart_commr/core/media/upload_preference.dart';
import 'package:smart_commr/core/security/pin_service.dart';
import 'package:smart_commr/core/security/secret_store.dart';
import 'package:smart_commr/core/security/session_vault.dart';
import 'package:smart_commr/core/security/token_store.dart';
import 'package:smart_commr/core/services/connectivity_service.dart';
import 'package:smart_commr/core/services/device_identity_service.dart';
import 'package:smart_commr/core/services/power_service.dart';
import 'package:smart_commr/core/sync/backoff.dart';
import 'package:smart_commr/core/sync/network_service.dart';
import 'package:smart_commr/core/sync/pull_service.dart';
import 'package:smart_commr/core/sync/push_service.dart';
import 'package:smart_commr/core/sync/sync_engine.dart';
import 'package:smart_commr/core/sync/wipe_service.dart';
import 'package:smart_commr/features/communities/data/community_repository.dart';

import '../helpers/fake_http.dart';
import '../helpers/fakes.dart';

/// The engine that composes push, pull and wipe (BUILD_PLAN 5.2–5.4, 5.7).
void main() {
  late AppDatabase db;
  late FakeHttp http;
  late DefaultSyncEngine engine;
  late FakeConnectivity connectivity;
  late SharedPreferences prefs;
  var wiped = 0;

  const batchPath = 'POST /api/v1/sync/batch';

  /// Scripts every pull endpoint with an empty, already-current response.
  void scriptQuietPulls() {
    http.ok('GET /api/v1/sync/schemas',
        {'items': <Map<String, dynamic>>[], 'next_cursor': null});
    http.ok('GET /api/v1/sync/reference', {
      'items': <Map<String, dynamic>>[],
      'tombstones': <Map<String, dynamic>>[],
      'scoring_weights': <Map<String, dynamic>>[],
      'next_cursor': null,
    });
    http.ok('GET /api/v1/sync/settlements', {
      'items': <Map<String, dynamic>>[],
      'tombstones': <Map<String, dynamic>>[],
      'next_cursor': 'c',
      'complete': true,
      'reset': false,
    });
    http.ok('GET /api/v1/projects/', <Map<String, dynamic>>[]);
    http.ok('GET /api/v1/sync/inbox', {
      'outcomes': <Map<String, dynamic>>[],
      'wipe': false,
      'next_cursor': null,
    });
  }

  void scriptWipeInbox() {
    http.ok('GET /api/v1/sync/schemas',
        {'items': <Map<String, dynamic>>[], 'next_cursor': null});
    http.ok('GET /api/v1/sync/reference', {
      'items': <Map<String, dynamic>>[],
      'tombstones': <Map<String, dynamic>>[],
      'scoring_weights': <Map<String, dynamic>>[],
      'next_cursor': null,
    });
    http.ok('GET /api/v1/sync/settlements', {
      'items': <Map<String, dynamic>>[],
      'tombstones': <Map<String, dynamic>>[],
      'next_cursor': 'c',
      'complete': true,
      'reset': false,
    });
    http.ok('GET /api/v1/projects/', <Map<String, dynamic>>[]);
    http.ok('GET /api/v1/sync/inbox', {
      'outcomes': <Map<String, dynamic>>[],
      'wipe': true,
      'next_cursor': null,
    });
  }

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    db = AppDatabase.forTesting();
    http = FakeHttp();
    connectivity = FakeConnectivity(online: true);
    wiped = 0;

    final api = fakeApiClient(http);
    final diag = DiagLog(db);
    final secrets = InMemorySecretStore();
    engine = DefaultSyncEngine(
      push: PushService(api, db, DeviceIdentityService(db), diag),
      pull: PullService(api, db, CommunityRepository(db), diag),
      network: NetworkService(connectivity, api),
      db: db,
      diag: diag,
      wipe: WipeService(
        prefs: prefs,
        db: db,
        tokens: TokenStore(secrets),
        vault: SessionVault(secrets, directory: Directory.systemTemp.create),
        pins: PinService(secrets, iterations: 1),
        diag: diag,
      ),
      onWiped: () => wiped++,
    );
    await db.kvPut(DeviceIdentityService.deviceIdKey, 'handset-TEST');
  });

  tearDown(() async {
    await engine.dispose();
    await db.close();
  });

  Future<void> queueCapture(String id, {int seq = 1}) async {
    final now = DateTime.utc(2026, 7, 26);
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
  }

  test('a queue that cannot be measured is treated as full, not as empty',
      () async {
    // The defect behind "it only sends when I close and reopen the app",
    // confirmed from the server's own access log on 2026-08-17: full pulls at
    // 14:58, 15:02, 16:24 and 18:18, and exactly **one** batch POST in 48 hours
    // — the relaunch.
    //
    // `_queueDepth()` bounds `pendingCount()` at two seconds so the run's first
    // log line is never delayed by a busy database, and returns -1 when it
    // cannot answer. Two seconds is not generous against SQLCipher on a
    // mid-range handset that is committing a capture and its photo at the same
    // moment, so -1 happens in the field. It was then read through `depth > 0`,
    // `remaining > 0` and `queueDepth <= 0` — three comparisons that each turn
    // "I do not know" into "there is nothing there", the least safe reading
    // available in an app whose premise is that captured work survives.
    //
    // All three then went wrong at once: the reachability check was asked with
    // `hasWork: false` so it probed instead of sending, no retry was scheduled,
    // and the banner settled on "All data sent" over a capture that had never
    // left the phone.
    final localApi = fakeApiClient(http);
    final localDiag = DiagLog(db);
    final slowPush =
        _SlowCountPush(localApi, db, DeviceIdentityService(db), localDiag);
    final slowEngine = DefaultSyncEngine(
      push: slowPush,
      pull: PullService(localApi, db, CommunityRepository(db), localDiag),
      network: NetworkService(connectivity, localApi),
      db: db,
      diag: localDiag,
    );
    addTearDown(slowEngine.dispose);

    await queueCapture('c1');
    http.ok('GET /api/v1/', null);
    http.ok(batchPath, {
      'batch_no': 1,
      'received_at': '2026-07-26T09:00:00Z',
      'results': [
        {
          'client_uuid': 'c1',
          'server_id': 's1',
          'status': 'accepted',
          'reason': '',
          'errors': <dynamic>[],
        }
      ],
      'id_map': <String, String>{},
      'clock_skew_seconds': null,
    });
    scriptQuietPulls();

    await slowEngine.syncNow();

    // The push was attempted. Before the fix this run asked a probe instead and
    // the capture stayed on the device.
    expect(
      http.seen.map((r) => r.path),
      contains('/api/v1/sync/batch'),
      reason: 'an unmeasurable queue must behave like a full one',
    );
    // And it must never report "everything is sent" off a measurement it did
    // not manage to take.
    expect(slowEngine.state.lastOutcome, isNot(SyncOutcome.upToDate));
  });

  test('offline: with work queued the run tries the push itself, and says so',
      () async {
    connectivity.setOnline(false);
    // A dead socket, which is what "no route" actually looks like from Dart.
    // Scripted explicitly rather than left unhandled: an unscripted route fails
    // as a *protocol* error, the run reads that as a server problem and carries
    // on to the pull, and the test would then be asserting something other than
    // the offline path it is named for.
    http.offline(batchPath);
    await queueCapture('c1');

    await engine.syncNow();

    // **The one request is the PUSH, not a probe** — and this assertion has now
    // moved twice, which is the whole history of this defect in three lines:
    //
    //  * originally `isEmpty`: the plugin's word was final, nothing was tried,
    //    and a misreporting Infinix sat on a capture for hours (2026-08-10);
    //  * then `hasLength(1)` on `/api/v1/`: a claim of "no interface" bought a
    //    probe — but a probe that fails still ended the run, and a 4-second
    //    probe fails against a server slow to wake. Reported from the field
    //    2026-08-15 as "it says no signal and I must reopen the app";
    //  * now the push itself, because with something to send, asking is
    //    strictly worse than trying: the push has real timeouts and classifies
    //    its own failures, where a probe collapses every one of them to
    //    "offline".
    expect(http.seen, hasLength(1));
    expect(http.seen.single.path, '/api/v1/sync/batch',
        reason: 'no probe was spent; the outbox drain is the reachability test');
    expect(engine.state.lastOutcome, SyncOutcome.offline);
    expect(engine.state.running, isFalse);
    // The capture is untouched. Offline is a fact about the world.
    final row = await db.select(db.submissions).getSingle();
    expect(row.state, SubmissionState.queued.name);

    // And the log says how much work was waiting when it gave up.
    //
    // Without this number "skipped, offline" is uninterpretable: a device with
    // a full queue and no route reads exactly like a device with nothing to
    // send. A whole day of on-device debugging (2026-07-27) turned on not
    // being able to tell those apart from the log — the banner said "All data
    // sent" while My Work said "Waiting 2", and nothing recorded which was
    // true, because the two count different things (outbox rows vs submission
    // states).
    final started = (await DiagLog(db).recent())
        .firstWhere((e) => e.event == DiagEvent.syncRunStarted);
    expect(started.detailJson, contains('"queue_depth":1'));
  });

  test('push happens before pull', () async {
    // A flaky connection that affords one round trip should spend it carrying
    // the worker's own captures out, not somebody's option-list edit in.
    await queueCapture('c1');
    http.ok('GET /api/v1/', null);
    http.ok(batchPath, {
      'batch_no': 1,
      'received_at': '2026-07-26T09:00:00Z',
      'results': [
        {
          'client_uuid': 'c1',
          'server_id': 's1',
          'status': 'accepted',
          'reason': '',
          'errors': <dynamic>[],
        }
      ],
      'id_map': <String, String>{},
      'clock_skew_seconds': null,
    });
    scriptQuietPulls();

    await engine.syncNow();

    final paths = http.seen.map((o) => o.path).toList();
    expect(paths.indexOf('/api/v1/sync/batch'),
        lessThan(paths.indexOf('/api/v1/sync/schemas')));
    expect(engine.state.pushed, 1);
  });

  test('an empty outbox with current streams reports up to date', () async {
    http.ok('GET /api/v1/', null);
    scriptQuietPulls();

    await engine.syncNow();

    expect(engine.state.lastOutcome, SyncOutcome.upToDate);
  });

  test('a queue waiting out a backoff is NOT reported as all data sent',
      () async {
    // The Phase 5 contradiction, in one assertion: the banner said "All data
    // sent" while My Work said "Waiting n". `PushStop.nothingEligible` means
    // nothing was eligible *this second* — a row inside its backoff window is
    // still waiting — and mapping that to `upToDate` told a worker their day
    // had left the handset when it had not. Two readouts on one device
    // disagreeing about that is the most expensive class of bug in this app's
    // history, so the outcome now reads the queue depth it already measures.
    await queueCapture('c1');
    await db.update(db.outboxEntries).write(OutboxEntriesCompanion(
          nextAttemptAt: Value(DateTime.now().add(const Duration(minutes: 30))),
        ));
    http.ok('GET /api/v1/', null);
    scriptQuietPulls();

    await engine.syncNow();

    expect(engine.state.lastOutcome, SyncOutcome.moreToDo);
    expect(http.callsTo(batchPath), 0, reason: 'nothing was eligible to send');
  });

  test('concurrent triggers coalesce into one run', () async {
    // Four triggers plus a background task means overlapping calls are
    // routine, and two drains racing over one outbox is how a batch number
    // gets reused.
    await queueCapture('c1');
    http.ok('GET /api/v1/', null);
    http.ok(batchPath, {
      'batch_no': 1,
      'received_at': '2026-07-26T09:00:00Z',
      'results': [
        {
          'client_uuid': 'c1',
          'server_id': 's1',
          'status': 'accepted',
          'reason': '',
          'errors': <dynamic>[],
        }
      ],
      'id_map': <String, String>{},
      'clock_skew_seconds': null,
    });
    scriptQuietPulls();

    await Future.wait([engine.syncNow(), engine.syncNow(), engine.syncNow()]);

    expect(http.callsTo(batchPath), 1);
  });

  test('a pull that throws is contained: the run reports, the engine survives',
      () async {
    http.ok('GET /api/v1/', null);
    http.ok('GET /api/v1/sync/schemas',
        {'items': <Map<String, dynamic>>[], 'next_cursor': null});
    http.fail('GET /api/v1/sync/reference',
        status: 500, errorCode: 'INTERNAL_ERROR');

    await engine.syncNow();

    expect(engine.state.lastOutcome, SyncOutcome.serverProblem);
    expect(engine.state.running, isFalse);

    // And the next trigger still works.
    http.ok('GET /api/v1/', null);
    scriptQuietPulls();
    await engine.syncNow();
    expect(engine.state.lastOutcome, SyncOutcome.upToDate);
  });

  test('a session problem is reported as sign-in needed, not as offline',
      () async {
    await queueCapture('c1');
    http.ok('GET /api/v1/', null);
    http.fail(batchPath, status: 403, errorCode: 'FORBIDDEN');

    await engine.syncNow();

    expect(engine.state.lastOutcome, SyncOutcome.signInNeeded);
    // The pull is skipped: it would ask the same dead session the same
    // question three more times.
    expect(http.callsTo('GET /api/v1/sync/schemas'), 0);
  });

  test('running never stays set, whatever the run did', () async {
    // The banner's spinner is driven straight off `running`.
    connectivity.setOnline(false);
    final seen = <bool>[];
    final sub = engine.runs.listen((run) => seen.add(run.running));
    addTearDown(sub.cancel);

    await engine.syncNow();
    // Broadcast events are delivered on later microtasks, so the run finishing
    // is not the same moment as the listener hearing about it.
    await _settle();

    expect(seen.first, isTrue);
    expect(seen.last, isFalse);
  });

  test('a wipe instruction is carried out and announced once', () async {
    await queueCapture('c1');
    http.ok('GET /api/v1/', null);
    http.ok(batchPath, {
      'batch_no': 1,
      'received_at': '2026-07-26T09:00:00Z',
      'results': [
        {
          'client_uuid': 'c1',
          'server_id': 's1',
          'status': 'accepted',
          'reason': '',
          'errors': <dynamic>[],
        }
      ],
      'id_map': <String, String>{},
      'clock_skew_seconds': null,
    });
    scriptWipeInbox();

    await engine.syncNow();

    expect(engine.state.lastOutcome, SyncOutcome.wiped);
    expect(wiped, 1);
    // The store is empty and the boot half is armed.
    expect(await db.select(db.submissions).get(), isEmpty);
    expect(prefs.getBool(WipeService.prefsPendingKey), isTrue);
  });

  test('foregrounding syncs and arms the reconnect trigger', () async {
    http.ok('GET /api/v1/', null);
    scriptQuietPulls();
    // A second run's worth of scripts, for the reconnect.
    http.ok('GET /api/v1/', null);
    scriptQuietPulls();

    engine.onAppForegrounded();
    await _settle();
    expect(http.callsTo('GET /api/v1/sync/inbox'), 1);

    connectivity.setOnline(false);
    connectivity.setOnline(true);
    await _settle();
    expect(http.callsTo('GET /api/v1/sync/inbox'), 2);

    // Backgrounding disarms it: a radio event while the screen is off must not
    // wake the app (M-NFR-004 battery budget).
    engine.onAppBackgrounded();
    connectivity.setOnline(false);
    connectivity.setOnline(true);
    await _settle();
    expect(http.callsTo('GET /api/v1/sync/inbox'), 2);
  });

  test('scheduleBackground delegates to the registrar it was given', () async {
    var registered = 0;
    final api = fakeApiClient(http);
    final diag = DiagLog(db);
    final withRegistrar = DefaultSyncEngine(
      push: PushService(api, db, DeviceIdentityService(db), diag),
      pull: PullService(api, db, CommunityRepository(db), diag),
      network: NetworkService(connectivity, api),
      db: db,
      diag: diag,
      registerBackgroundTask: () async => registered++,
    );
    addTearDown(withRegistrar.dispose);

    await withRegistrar.scheduleBackground();

    expect(registered, 1);
  });

  test('a connectivity plugin that lies cannot stop a queued capture leaving',
      () async {
      // The end-to-end shape of the 2026-08-10 defect: the plugin says there is
      // no interface, the server is perfectly reachable, and a capture is
      // waiting. Before the fix the run ended at the reachability gate with
      // `sync_skipped_offline` and no socket opened; the record sat in My Work
      // under "Waiting to send" while the phone had DNS, ICMP and TCP/443 to the
      // instance the entire time.
    await queueCapture('c1');
    connectivity.setOnline(false);
    http.ok('GET /api/v1/', null);
    http.ok(batchPath, {
      'batch_no': 1,
      'received_at': '2026-08-10T11:43:00Z',
      'results': [
        {
          'client_uuid': 'c1',
          'server_id': 's1',
          'status': 'accepted',
          'reason': '',
          'errors': <dynamic>[],
        }
      ],
      'id_map': <String, String>{},
    });
    scriptQuietPulls();

    await engine.syncNow();

    expect(http.callsTo(batchPath), 1,
        reason: 'the capture must have been offered to the server');
    final row = await db.select(db.submissions).getSingle();
    expect(row.state, SubmissionState.synced.name);
    expect(engine.state.lastOutcome, isNot(SyncOutcome.offline));
  });

  test('with nothing queued, a plugin saying offline still saves the round trip',
      () async {
    // The battery rule the gate exists for is unchanged: an empty outbox loses
    // nothing by believing the plugin, and a handset on the move must not spend
    // a probe per trigger.
    connectivity.setOnline(false);

    await engine.syncNow();

    expect(http.seen, isEmpty);
    expect(engine.state.lastOutcome, SyncOutcome.offline);
  });

  test('refetchReferenceData forgets every cursor BEFORE the run, the inbox '
      'included', () async {
    // Order is the whole point. Forgetting after the run — or from inside one
    // already in flight, which `syncNow`'s coalescing would happily do — lets
    // that run write its old cursor back on the page it is holding, leaving the
    // mirrors exactly as they were while the worker is told it worked.
    //
    // The inbox used to be spared, so the two mirrors a worker is likeliest to
    // press this for — the MON-01 activity list and the DIP schedule — were the
    // two it could not refresh. The wipe instruction it was spared *for* is not
    // cursored at all; see `pull_service_test.dart`.
    await db.into(db.syncCursors).insertOnConflictUpdate(SyncCursorsCompanion(
          stream: const Value('reference'),
          cursor: const Value('ref-9'),
          updatedAt: Value(DateTime.now()),
        ));
    await db.into(db.syncCursors).insertOnConflictUpdate(SyncCursorsCompanion(
          stream: const Value('inbox'),
          cursor: const Value('inbox-9'),
          updatedAt: Value(DateTime.now()),
        ));
    await db.into(db.syncCursors).insertOnConflictUpdate(SyncCursorsCompanion(
          stream: const Value('settlements'),
          cursor: const Value('settle-9'),
          updatedAt: Value(DateTime.now()),
        ));
    http.ok('GET /api/v1/', null);
    scriptQuietPulls();

    await engine.refetchReferenceData();

    final reference = http.seen.firstWhere(
        (o) => o.path == '/api/v1/sync/reference');
    expect(reference.queryParameters.containsKey('cursor'), isFalse,
        reason: 'the run must ask from scratch');

    // …and so did the inbox, which is the point of the change: the activity list
    // and the DIP schedule are asked for again rather than left as they were.
    final inbox =
        http.seen.firstWhere((o) => o.path == '/api/v1/sync/inbox');
    expect(inbox.queryParameters.containsKey('cursor'), isFalse);

    // Settlements too: with no cursor the server answers `reset`, and the
    // device replaces what it holds (contract §7.19).
    final settlements =
        http.seen.firstWhere((o) => o.path == '/api/v1/sync/settlements');
    expect(settlements.queryParameters.containsKey('cursor'), isFalse);
  });

  test('the media upload preference gates media and NEVER the forms', () async {
    // The companion to 11.3's "a full budget never blocks a form". Here the
    // reason media is held is a *preference*, and the danger is the same: a
    // worker who said "photographs on Wi-Fi only" has said something about their
    // data plan, not about whether their work should reach the office.
    //
    // The uploader is a real one whose drain would throw if it ran (its api
    // client has no script for the media endpoints), so a preference that failed
    // to hold would show up as an error rather than as a silent pass.
    final diag = DiagLog(db);
    final api = fakeApiClient(http);
    final tmp = await Directory.systemTemp.createTemp('commr_pref_engine');
    addTearDown(() => tmp.delete(recursive: true));
    final vault = MediaVault(storage: InMemorySecretStore(), root: tmp);
    final queue = AttendanceSheetQueue(
        db, vault, diag, MediaBudget(db, vault, diag));
    await queue.queueSheet(
        bytes: Uint8List.fromList(List<int>.generate(64, (i) => i)),
        activityTitle: 'Held back');

    final uploads = UploadPreference(prefs, _MeteredConnectivity(), const _Unplugged());
    await uploads.setWifiOnly(true);

    final gated = DefaultSyncEngine(
      push: PushService(api, db, DeviceIdentityService(db), diag),
      pull: PullService(api, db, CommunityRepository(db), diag),
      sheets: AttendanceSheetUploader(db, api, vault, diag),
      uploads: uploads,
      network: NetworkService(connectivity, api),
      db: db,
      diag: diag,
    );
    addTearDown(gated.dispose);

    scriptQuietPulls();
    http.ok('GET /api/v1/', null);
    http.ok(batchPath, {
      'batch_no': 1,
      'received_at': '2026-07-26T09:00:00Z',
      'results': [
        {
          'client_uuid': 'form-1',
          'server_id': 'srv-1',
          'status': 'accepted',
          'reason': '',
          'errors': <dynamic>[],
        }
      ],
      'id_map': <String, String>{},
      'clock_skew_seconds': null,
    });
    await queueCapture('form-1');

    await gated.syncNow();
    await _settle();

    // The form went, on mobile data, because forms never consult the preference.
    final form = await (db.select(db.submissions)
          ..where((t) => t.id.equals('form-1')))
        .getSingle();
    expect(form.state, SubmissionState.synced.name);
    expect(
        http.seen.map((o) => '${o.method} ${o.path}'), contains(batchPath));

    // The sheet did not, and the reason is on the record rather than nowhere.
    final sheet = await db.select(db.mediaIndexEntries).getSingle();
    expect(sheet.uploadState, MediaUploadState.pending);
    expect(sheet.attemptCount, 0);
    final log = await db.select(db.diagEntries).get();
    expect(log.map((e) => e.event), contains(DiagEvent.mediaUploadDeferred));
  });

  group('a photograph is work, even when the outbox is empty', () {
    // Reported from an Infinix X6837 on 2026-09-23: an attendance sheet sat at
    // "Waiting to send" while the same handset pinged the instance at 223 ms,
    // and pressing Send now did nothing at all.
    //
    // Its own log held the proof. Every run read `queue_depth: 0` — the form had
    // already been accepted — so the engine consulted the reachability probe
    // instead of deferring to the push; the probe answered "silent" in 2 ms; and
    // the run **returned at the offline gate**, which sits above both the push
    // and the media drain. One run in the middle had a form queued as well, and
    // that one skipped the probe, reached the server and was accepted. The
    // photograph's only difference was that nothing counted it as work.
    //
    // `PushService.pendingCount` counts `outbox_entries`; a sheet lives in
    // `media_index_entries`. Everything this file records about not trusting the
    // probe — "a plugin that is wrong must not be able to strand a worker's
    // data" — covered forms only.
    const uploadUrl = 'https://storage.test.local/bucket/object?X-Amz-Expires=900';

    Future<DefaultSyncEngine> engineWithASheet({required bool queueSheet}) async {
      final diag = DiagLog(db);
      final api = fakeApiClient(http);
      final tmp = await Directory.systemTemp.createTemp('commr_media_gate');
      addTearDown(() => tmp.delete(recursive: true));
      final vault = MediaVault(storage: InMemorySecretStore(), root: tmp);
      if (queueSheet) {
        await AttendanceSheetQueue(db, vault, diag, MediaBudget(db, vault, diag))
            .queueSheet(
          bytes: Uint8List.fromList(List<int>.generate(64, (i) => i)),
          activityTitle: 'UAT session',
        );
      }
      final engine = DefaultSyncEngine(
        push: PushService(api, db, DeviceIdentityService(db), diag),
        pull: PullService(api, db, CommunityRepository(db), diag),
        sheets: AttendanceSheetUploader(db, api, vault, diag),
        network: NetworkService(connectivity, api),
        db: db,
        diag: diag,
      );
      addTearDown(engine.dispose);
      return engine;
    }

    test('the dead probe is bypassed and the sheet is sent', () async {
      // The probe cannot answer — the exact condition that stranded the sheet.
      // The radio still claims an interface, as it did on the handset.
      http.offline('GET /api/v1/');
      scriptQuietPulls();
      http.ok('POST /api/v1/media/uploads',
          {'id': 'media-1', 'upload_url': uploadUrl, 'expires_in': 900});
      http.bytes('PUT $uploadUrl', const <int>[]);
      http.ok('POST /api/v1/media/uploads/media-1/confirm',
          {'id': 'media-1', 'uploaded': true});
      http.ok('POST /api/v1/attendance-sheets',
          {'id': 'sheet-1', 'state': 'uploaded'});

      final engine = await engineWithASheet(queueSheet: true);
      await engine.syncNow();
      await _settle();

      // It reached the server, which it could not do before: the run used to end
      // above the media drain.
      final sheet = await db.select(db.mediaIndexEntries).getSingle();
      expect(sheet.uploadState, MediaUploadState.parked);
      expect(sheet.parkedRecordId, 'sheet-1');

      // And the run said so rather than claiming there was nothing to send.
      final log = await db.select(db.diagEntries).get();
      expect(log.map((e) => e.event), isNot(contains(DiagEvent.syncSkippedOffline)));
    });

    test('with nothing photographed the gate still holds', () async {
      // The other half, and the reason this is not just "delete the gate": with
      // an empty outbox and no sheet there is genuinely nothing to send, and a
      // dead probe should still end the run rather than spend a doomed push.
      http.offline('GET /api/v1/');

      final engine = await engineWithASheet(queueSheet: false);
      await engine.syncNow();
      await _settle();

      final log = await db.select(db.diagEntries).get();
      expect(log.map((e) => e.event), contains(DiagEvent.syncSkippedOffline));
      // Nothing was attempted beyond the probe itself.
      expect(http.seen.map((o) => o.path), everyElement('/api/v1/'));
    });
  });

  // ------------------------------------------------ retrying without being ----
  //                                                            asked to
  //
  // Reported 2026-08-15: "any time I complete a form it says no signal even
  // when I am sure there is internet, and I have to close the app and reopen it
  // before it sends." A run that ended `offline` scheduled nothing, so the
  // *only* remaining triggers were reopening the app, a radio flip,
  // pull-to-refresh, or another capture. Reopening was the one the worker found.

  group('the engine retries by itself while work is queued', () {
    /// A ladder short enough to test with real time.
    DefaultSyncEngine engineWithFastRetry() {
      final api = fakeApiClient(http);
      final diag = DiagLog(db);
      return DefaultSyncEngine(
        push: PushService(api, db, DeviceIdentityService(db), diag),
        pull: PullService(api, db, CommunityRepository(db), diag),
        network: NetworkService(connectivity, api),
        db: db,
        diag: diag,
        retryBackoff: const Backoff(
          first: Duration(milliseconds: 20),
          factor: 2,
          ceiling: Duration(milliseconds: 60),
          jitter: 0,
        ),
      );
    }

    test('a failed send is tried again, with nobody touching the app',
        () async {
      await engine.dispose();
      engine = engineWithFastRetry();
      http.offline(batchPath);
      await queueCapture('c1');

      await engine.syncNow();
      expect(http.callsTo(batchPath), 1, reason: 'the first attempt');

      // Nothing is tapped, nothing is reopened, no lifecycle event fires.
      await _settle();

      expect(http.callsTo(batchPath), greaterThan(1),
          reason: 'the engine tried again on its own — the whole point');
    });

    test('nothing queued means nothing retried', () async {
      // The battery rule. An idle handset must not wake the radio on a ladder.
      await engine.dispose();
      engine = engineWithFastRetry();
      connectivity.setOnline(false);

      await engine.syncNow();
      final after = http.seen.length;
      await _settle();

      expect(http.seen.length, after, reason: 'an empty outbox retries nothing');
    });

    test('a sign-in problem is not retried — it needs a person', () async {
      await engine.dispose();
      engine = engineWithFastRetry();
      http.fail(batchPath, status: 401, errorCode: 'UNAUTHORIZED');
      await queueCapture('c1');

      await engine.syncNow();
      expect(engine.state.lastOutcome, SyncOutcome.signInNeeded);
      final after = http.callsTo(batchPath);
      await _settle();

      // Hammering an expired session neither fixes it nor tells anyone; the
      // badge routes to /reauth instead.
      expect(http.callsTo(batchPath), after);
    });

    test('going to the background cancels the pending retry', () async {
      // A ladder that survived backgrounding would duplicate the hourly
      // WorkManager task and spend the battery M-NFR-004 budgets, for a screen
      // nobody is looking at.
      await engine.dispose();
      engine = engineWithFastRetry();
      http.offline(batchPath);
      await queueCapture('c1');

      await engine.syncNow();
      final after = http.callsTo(batchPath);
      engine.onAppBackgrounded();
      await _settle();

      expect(http.callsTo(batchPath), after);
    });
  });

  test('a capture queued mid-run is sent without waiting for the next trigger',
      () async {
    // `syncNow` coalesces, and a caller that joined a run already past its
    // drain was told "a sync is happening" when what it asked was "send what I
    // just wrote". Nothing re-ran, so the record waited for the app to be
    // reopened — the same symptom by a different route, and one the retry
    // ladder would only paper over minutes later.
    await queueCapture('c1');
    http.ok('GET /api/v1/', null);
    http.ok(batchPath, {
      'batch_no': 1,
      'received_at': '2026-07-26T09:00:00Z',
      'results': [
        {
          'client_uuid': 'c1',
          'server_id': 's1',
          'status': 'accepted',
          'reason': '',
          'errors': <dynamic>[],
        }
      ],
      'id_map': <String, String>{},
      'clock_skew_seconds': null,
    });
    scriptQuietPulls();

    final first = engine.syncNow();
    // A second trigger arrives while the first is still in flight.
    final joined = engine.syncNow();
    await Future.wait([first, joined]);
    await _settle();

    // Asserted on a PULL, not on the batch: by the time the follow-up runs,
    // c1 has been accepted and left the outbox, so a second batch POST would
    // prove nothing. What matters is that a whole second run happened at all —
    // before this, the joined caller was told "a sync is happening" and the
    // engine stopped, so anything queued during the first run waited for an
    // external trigger.
    expect(http.callsTo('GET /api/v1/sync/schemas'), 2,
        reason: 'the trigger that arrived mid-run earned its own run');
  });
}

/// Mobile data: metered, definitely.
class _MeteredConnectivity implements ConnectivityService {
  @override
  Future<bool> isOnline() async => true;

  @override
  Stream<bool> get onlineChanges => const Stream.empty();

  @override
  Future<bool?> isUnmetered() async => false;
}

/// Not charging, definitely — so a `chargingOnly` preference would also hold.
class _Unplugged extends PowerService {
  const _Unplugged() : super(channel: const MethodChannel('test/power'));

  @override
  Future<bool?> isCharging() async => false;
}


Future<void> _settle() async {
  for (var i = 0; i < 40; i++) {
    await Future<void>.delayed(const Duration(milliseconds: 1));
  }
}

/// A push whose queue measurement never answers in time, which is what a busy
/// SQLCipher database looks like from `_queueDepth()`.
class _SlowCountPush extends PushService {
  _SlowCountPush(super.api, super.db, super.device, super.diag);

  @override
  Future<int> pendingCount() =>
      Future.delayed(const Duration(seconds: 30), () => 1);
}
