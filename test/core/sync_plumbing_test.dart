import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:smart_commr/core/db/app_database.dart';
import 'package:smart_commr/core/db/db_key_manager.dart';
import 'package:smart_commr/core/diagnostics/diag_log.dart';
import 'package:smart_commr/core/media/media_vault.dart';
import 'package:smart_commr/core/security/pin_service.dart';
import 'package:smart_commr/core/security/secret_store.dart';
import 'package:smart_commr/core/security/session_vault.dart';
import 'package:smart_commr/core/security/token_store.dart';
import 'package:smart_commr/core/services/connectivity_service.dart';
import 'package:smart_commr/core/sync/backoff.dart';
import 'package:smart_commr/core/sync/network_service.dart';
import 'package:smart_commr/core/sync/wipe_service.dart';

import '../helpers/fake_http.dart';
import '../helpers/fakes.dart';

/// The small pieces the engine leans on: backoff, reachability, the wipe
/// sequence, and the diagnostics ring buffer.
void main() {
  // ------------------------------------------------------------- backoff ----

  group('Backoff', () {
    const policy =
        Backoff(first: Duration(seconds: 10), factor: 4, jitter: 0);

    test('grows geometrically from the first failure', () {
      expect(policy.delayFor(1), const Duration(seconds: 10));
      expect(policy.delayFor(2), const Duration(seconds: 40));
      expect(policy.delayFor(3), const Duration(minutes: 160 ~/ 60,
          seconds: 160 % 60));
    });

    test('never exceeds the ceiling, however long a device has been failing',
        () {
      // A handset offline for a fortnight must not compute its way to a delay
      // measured in years — or, via overflow, to a negative one.
      expect(policy.delayFor(50), policy.ceiling);
      expect(policy.delayFor(10000), policy.ceiling);
    });

    test('attempt 0 or less means "now"', () {
      expect(policy.delayFor(0), Duration.zero);
      expect(policy.delayFor(-1), Duration.zero);
    });

    test('jitter stays inside its band and never goes negative', () {
      // A whole team leaves the same site at once and hits the same tower;
      // without jitter their retries line up forever.
      const jittered = Backoff(first: Duration(seconds: 100), jitter: 0.25);
      final random = Random(42);
      for (var i = 0; i < 200; i++) {
        final delay = jittered.delayFor(1, random: random);
        expect(delay.inMilliseconds, greaterThanOrEqualTo(75000));
        expect(delay.inMilliseconds, lessThanOrEqualTo(125000));
      }
    });
  });

  // ------------------------------------------------------ network service ----

  group('NetworkService', () {
    test('an interface without a route is not reachable', () async {
      // The captive-portal case, and the SIM-with-no-data case: connectivity
      // says yes, the server says nothing.
      final http = FakeHttp();
      http.offline('GET /api/v1/');
      final network =
          NetworkService(FakeConnectivity(online: true), fakeApiClient(http));

      expect(await network.isReachable(), isFalse);
    });

    test('any HTTP answer counts — even 401', () async {
      // Conflating "no network" with "session expired" would tell a worker
      // they are offline when they are not.
      final http = FakeHttp();
      http.fail('GET /api/v1/', status: 401, errorCode: 'UNAUTHORIZED');
      final network =
          NetworkService(FakeConnectivity(online: true), fakeApiClient(http));

      expect(await network.isReachable(), isTrue);
    });

    test('no interface at all skips the round trip entirely', () async {
      final http = FakeHttp();
      final network =
          NetworkService(FakeConnectivity(online: false), fakeApiClient(http));

      expect(await network.isReachable(), isFalse);
      expect(http.seen, isEmpty);
    });

    test('a connectivity channel that never answers reads as offline, and does '
        'not wedge the engine forever', () async {
      // The failure this exists to prevent (observed on-device 2026-07-27):
      // `connectivity_plus` answers over the Android binder, and a channel that
      // never replies leaves the await outstanding with no built-in timeout.
      // `DefaultSyncEngine._run` asks this question before anything else, and
      // runs coalesce on a `_inFlight` future cleared in `whenComplete` — so a
      // single hung question stops the run completing and every later trigger
      // silently joins the dead run. Sync is then off for the life of the
      // process, while the banner goes on looking calm.
      //
      // The engine already treats a plugin that *throws* as offline; one that
      // never answers has to read the same way, and only a timeout can do it.
      final http = FakeHttp();
      final network = NetworkService(
        _MuteConnectivity(),
        fakeApiClient(http),
        interfaceTimeout: const Duration(milliseconds: 50),
      );

      expect(await network.isReachable(), isFalse);
      expect(http.seen, isEmpty, reason: 'no interface, so no round trip');

      // And the next question is still answerable — the service is not stuck.
      expect(await network.isReachable(force: true), isFalse);
    });

    test('a plugin that claims no interface cannot strand a queued capture',
        () async {
      // Observed on an Infinix X6837, 2026-08-10. The handset's WiFi was
      // VALIDATED as the default network, DNS resolved, ICMP ran at 170 ms and
      // TCP/443 to the instance connected — and `connectivity_plus` said there
      // was no interface. Every run logged `sync_skipped_offline` without
      // opening a socket, so a community mapping sat in the outbox for hours on
      // a phone that could reach the server the whole time.
      //
      // The plugin answers a weaker question (see NetworkService's docstring).
      // It may save a probe when nothing is waiting; it may not prevent one when
      // something is.
      //
      // **Strengthened 2026-08-16.** This used to assert the probe WAS tried
      // (`http.seen` had length 1). With work queued no probe is issued at all
      // now — the push is the test — so the assertion moved to the thing that
      // actually matters and was always the point: a plugin saying "no
      // interface" does not stop the run.
      final http = FakeHttp();
      http.ok('GET /api/v1/', null);
      final network =
          NetworkService(FakeConnectivity(online: false), fakeApiClient(http));

      expect(await network.isReachable(hasWork: true), isTrue);
      expect(http.seen, isEmpty,
          reason: 'with work queued the push decides, so no probe is spent');
    });

    test('a hung connectivity channel does not strand a queued capture either',
        () async {
      // Same rule, applied to the 2026-07-27 hang: a plugin that never answers
      // is indistinguishable from one that answers "none", and neither may cost
      // a worker their data. Since 2026-08-16 that costs not even a probe — and
      // notably not the 5 s interface timeout either, because with work queued
      // the plugin is never consulted.
      final http = FakeHttp();
      http.ok('GET /api/v1/', null);
      final network = NetworkService(
        _MuteConnectivity(),
        fakeApiClient(http),
        interfaceTimeout: const Duration(milliseconds: 50),
      );

      expect(await network.isReachable(hasWork: true), isTrue);
      expect(http.seen, isEmpty,
          reason: 'no probe, and no waiting on a channel that never answers');
    });

    test('check() says which half failed, so the log can be read later',
        () async {
      // `sync_skipped_offline` carried nothing for a year, and settling whether
      // the plugin had said "none" or had hung took the *server's* access logs.
      final http = FakeHttp();

      final skipped = await NetworkService(
        FakeConnectivity(online: false),
        fakeApiClient(http),
      ).check();
      expect(skipped.hasInterface, isFalse);
      expect(skipped.probeCode, 'skipped');
      expect(skipped.reachable, isFalse);

      http.offline('GET /api/v1/');
      final silent = await NetworkService(
        FakeConnectivity(online: true),
        fakeApiClient(http),
      ).check();
      expect(silent.hasInterface, isTrue);
      expect(silent.probeCode, 'silent',
          reason: 'the interface was up and the server still said nothing');

      http.ok('GET /api/v1/', null);
      final answered = await NetworkService(
        FakeConnectivity(online: true),
        fakeApiClient(http),
      ).check();
      expect(answered.probeCode, 'answered');
      expect(answered.reachable, isTrue);
    });

    test('the answer is cached for the TTL, then re-probed', () async {
      final http = FakeHttp();
      for (var i = 0; i < 3; i++) {
        http.ok('GET /api/v1/', null);
      }
      var now = DateTime.utc(2026, 7, 26, 12);
      final network = NetworkService(
        FakeConnectivity(online: true),
        fakeApiClient(http),
        ttl: const Duration(seconds: 20),
        now: () => now,
      );

      await network.isReachable();
      await network.isReachable();
      expect(http.callsTo('GET /api/v1/'), 1, reason: 'cached inside the TTL');

      now = now.add(const Duration(seconds: 21));
      await network.isReachable();
      expect(http.callsTo('GET /api/v1/'), 2);
    });

    test('force skips the cache, because "try again" must try', () async {
      final http = FakeHttp();
      http.ok('GET /api/v1/', null);
      http.ok('GET /api/v1/', null);
      final network =
          NetworkService(FakeConnectivity(online: true), fakeApiClient(http));

      await network.isReachable();
      await network.isReachable(force: true);
      expect(http.callsTo('GET /api/v1/'), 2);
    });

    test('a radio event only fires a reconnect once a probe confirms it',
        () async {
      final http = FakeHttp();
      // First interface-up is a portal that answers nothing; second is real.
      http.offline('GET /api/v1/');
      http.ok('GET /api/v1/', null);
      final connectivity = FakeConnectivity(online: false);
      final network = NetworkService(connectivity, fakeApiClient(http));
      addTearDown(network.dispose);

      // The probe is a real async round trip through dio, so each radio event
      // needs the event loop drained before its verdict is in.
      Future<void> settle() async {
        for (var i = 0; i < 20; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 1));
        }
      }

      final reconnects = <void>[];
      network.reconnects.listen(reconnects.add);
      network.resume();

      connectivity.setOnline(true);
      await settle();
      expect(reconnects, isEmpty, reason: 'a portal is not a reconnect');

      connectivity.setOnline(false);
      connectivity.setOnline(true);
      await settle();
      expect(reconnects, hasLength(1));
    });

    test('pausing drops the subscription and the cached answer', () async {
      final http = FakeHttp();
      http.ok('GET /api/v1/', null);
      http.ok('GET /api/v1/', null);
      final connectivity = FakeConnectivity(online: true);
      final network = NetworkService(connectivity, fakeApiClient(http));
      addTearDown(network.dispose);

      network.resume();
      await network.isReachable();
      network.pause();

      // Whatever was true when the screen went off is not evidence now.
      await network.isReachable();
      expect(http.callsTo('GET /api/v1/'), 2);
    });
  });

  // ----------------------------------------------------------- diag log ----

  group('DiagLog', () {
    late AppDatabase db;

    setUp(() => db = AppDatabase.forTesting());
    tearDown(() => db.close());

    test('keeps only the newest rows, so a retry loop cannot grow the store',
        () async {
      final log = DiagLog(db, cap: 5);
      for (var i = 0; i < 20; i++) {
        await log.info('event_$i');
      }

      final rows = await log.recent();
      expect(rows, hasLength(lessThanOrEqualTo(6)));
      expect(rows.first.event, 'event_19', reason: 'newest first');
    });

    test('detail carries measurements and survives a round trip', () async {
      final log = DiagLog(db);
      await log.warn('push_batch_failed',
          {'batch_no': 7, 'status': 500, 'ok': false});

      final row = (await log.recent()).single;
      expect(row.level, 'warn');
      expect(row.detailJson, contains('"batch_no":7'));
      expect(row.detailJson, contains('"status":500'));
    });

    test('nulls are dropped rather than logged as noise', () async {
      final log = DiagLog(db);
      await log.info('sync_run_started', {'a': null});

      expect((await log.recent()).single.detailJson, isNull);
    });

    test('a detail value long enough to be content trips the debug assert',
        () async {
      // The tripwire that keeps a payload out of the buffer (M-NFR-005).
      final log = DiagLog(db);
      expect(
        () => log.info('bad', {'blob': 'x' * 500}),
        throwsA(isA<AssertionError>()),
      );
    });

    test('clear empties the buffer', () async {
      final log = DiagLog(db);
      await log.info('one');
      await log.clear();
      expect(await log.recent(), isEmpty);
    });
  });

  // --------------------------------------------------------- wipe service ----

  group('WipeService', () {
    late AppDatabase db;
    late SharedPreferences prefs;
    late InMemorySecretStore secrets;

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      prefs = await SharedPreferences.getInstance();
      db = AppDatabase.forTesting();
      secrets = InMemorySecretStore();
    });

    tearDown(() => db.close());

    WipeService build() => WipeService(
          prefs: prefs,
          db: db,
          tokens: TokenStore(secrets),
          vault: SessionVault(secrets, directory: Directory.systemTemp.create),
          pins: PinService(secrets, iterations: 1),
          diag: DiagLog(db),
        );

    test('execute empties the store, clears the secrets, and arms the boot half',
        () async {
      await db.kvPut('device_id', 'handset-1');
      await db.into(db.submissions).insert(SubmissionsCompanion.insert(
            id: 'c1',
            toolCode: 'mob04_community',
            formVersion: 1,
            payloadJson: '{"settlement_name":"Dawakin Kudu"}',
            state: 'queued',
            capturedAt: DateTime.utc(2026, 7, 26),
            seq: 1,
            updatedAt: DateTime.utc(2026, 7, 26),
          ));
      final tokens = TokenStore(secrets);
      await tokens.setRefreshToken('refresh-me');
      final pins = PinService(secrets, iterations: 1);
      await pins.setPin('4321');

      final wipe = WipeService(
        prefs: prefs,
        db: db,
        tokens: tokens,
        vault: SessionVault(secrets, directory: Directory.systemTemp.create),
        pins: pins,
        diag: DiagLog(db),
      );
      await wipe.execute();

      expect(await db.select(db.submissions).get(), isEmpty);
      // The device id went with it, so the next login mints a new one and the
      // server's wipe flag on the old device can never reach this handset.
      expect(await db.kvGet('device_id'), isNull);
      expect(await tokens.refreshToken(), anyOf(isNull, isEmpty));
      expect(await pins.isSet(), isFalse);
      expect(wipe.isPending, isTrue);
    });

    test('execute is idempotent — a second inbox pull must not break it',
        () async {
      final wipe = build();
      await wipe.execute();
      await wipe.execute();
      expect(wipe.isPending, isTrue);
    });

    test('the boot half destroys the key and the ciphertext, then disarms',
        () async {
      final dir = await Directory.systemTemp.createTemp('commr-wipe');
      addTearDown(() => dir.delete(recursive: true));
      final keys = DbKeyManager(InMemorySecretStore());
      await keys.getOrCreateKey();
      for (final name in [
        WipeService.dbFileName,
        '${WipeService.dbFileName}-wal',
        '${WipeService.dbFileName}-shm',
      ]) {
        await File('${dir.path}/$name').writeAsString('ciphertext');
      }
      await prefs.setBool(WipeService.prefsPendingKey, true);

      // The media directory goes too, and its key with it — a wipe that spared
      // it would leave photographed attendance sheets readable (Phase 9).
      final mediaDir = Directory(p.join(dir.path, 'media'))..createSync();
      File(p.join(mediaDir.path, 'sheet.bin')).writeAsStringSync('ciphertext');
      final mediaKeys = InMemorySecretStore();
      await mediaKeys.write(MediaVault.keyName, 'deadbeef');

      final ran = await WipeService.finishPendingAtBoot(
        prefs,
        dbKeys: keys,
        mediaVault: MediaVault(storage: mediaKeys),
        directory: () async => dir,
      );

      expect(ran, isTrue);
      expect(await keys.hasKey(), isFalse);
      // The WAL holds recent pages: deleting only the main file would leave
      // captures readable on disk.
      expect(dir.listSync(), isEmpty);
      expect(await mediaKeys.read(MediaVault.keyName), isNull);
      expect(prefs.getBool(WipeService.prefsPendingKey), isNull);
    });

    test('the boot half is a no-op when no wipe is pending', () async {
      final keys = DbKeyManager(InMemorySecretStore());
      await keys.getOrCreateKey();

      expect(
          await WipeService.finishPendingAtBoot(prefs,
              dbKeys: keys, mediaVault: MediaVault(storage: InMemorySecretStore())),
          isFalse);
      expect(await keys.hasKey(), isTrue);
    });
  });
}

/// A connectivity plugin whose platform channel never answers — the binder
/// hang that `NetworkService.interfaceTimeout` exists to survive.
class _MuteConnectivity implements ConnectivityService {
  @override
  Future<bool> isOnline() => Completer<bool>().future;

  /// Mute here too, for the same reason: a platform channel that never answers.
  @override
  Future<bool?> isUnmetered() => Completer<bool?>().future;

  @override
  Stream<bool> get onlineChanges => const Stream.empty();
}
