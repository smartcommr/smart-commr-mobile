import 'dart:convert';

import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_commr/core/db/app_database.dart';
import 'package:smart_commr/core/diagnostics/diag_log.dart';
import 'package:smart_commr/core/diagnostics/diagnostics_service.dart';
import 'package:smart_commr/core/services/device_identity_service.dart';
import 'package:smart_commr/core/sync/sync_keys.dart';

import '../helpers/fake_http.dart';

/// Field diagnostics (M-NFR-005, BUILD_PLAN 5.9).
///
/// This exists because analytics and crash SDKs are banned on this project.
/// The ban is the right call — these handsets hold household data about real
/// families — but it means the only way to find out why a phone stopped syncing
/// is a bundle the worker deliberately hands over. So the two properties under
/// test are: it contains measurements and never content, and it never lies to
/// the worker about whether it was sent.
void main() {
  late AppDatabase db;
  late FakeHttp http;
  late DiagLog log;
  late DiagnosticsService service;

  const diagnosticsPath = 'POST ${DiagnosticsService.endpoint}';

  setUp(() async {
    db = AppDatabase.forTesting();
    http = FakeHttp();
    log = DiagLog(db);
    service = DiagnosticsService(
      fakeApiClient(http),
      db,
      DeviceIdentityService(db),
      log,
    );
    await db.kvPut(DeviceIdentityService.deviceIdKey, 'handset-TEST');
  });

  tearDown(() => db.close());

  test('the bundle carries measurements: queue depth, freshness, skew',
      () async {
    await db.kvPut(DeviceIdentityService.seqCounterKey, '42');
    await db.kvPut(SyncKeys.lastClockSkewSeconds, '3.5');
    await db.into(db.syncCursors).insert(SyncCursorsCompanion.insert(
          stream: 'inbox',
          cursor: 'opaque',
          updatedAt: DateTime.utc(2026, 7, 26, 9),
        ));
    await db.into(db.submissions).insert(SubmissionsCompanion.insert(
          id: 'c1',
          toolCode: 'mob04_community',
          formVersion: 1,
          payloadJson: jsonEncode({'settlement_name': 'Dawakin Kudu'}),
          state: 'queued',
          capturedAt: DateTime.utc(2026, 7, 26),
          seq: 1,
          updatedAt: DateTime.utc(2026, 7, 26),
        ));
    await db.into(db.outboxEntries).insert(OutboxEntriesCompanion.insert(
          submissionId: 'c1',
          attemptCount: const Value(4),
          queuedAt: DateTime.utc(2026, 7, 26),
        ));
    await log.warn('push_batch_failed', {'batch_no': 3, 'status': 500});

    final bundle = await service.buildBundle();

    expect(bundle['device_id'], 'handset-TEST');
    expect(bundle['seq'], 42);
    expect(bundle['queue_depth'], 1);
    expect(bundle['queue_max_attempts'], 4);
    expect(bundle['last_clock_skew_seconds'], '3.5');
    expect((bundle['stream_freshness'] as Map)['inbox'], isNotNull);
    expect((bundle['events'] as List), hasLength(1));
  });

  test('the bundle carries no captured content', () async {
    // The whole justification for shipping this at all.
    await db.into(db.submissions).insert(SubmissionsCompanion.insert(
          id: 'c1',
          toolCode: 'mob04_community',
          formVersion: 1,
          payloadJson: jsonEncode({
            'settlement_name': 'Dawakin Kudu',
            'ward_head_phone': '08031234567',
          }),
          state: 'queued',
          capturedAt: DateTime.utc(2026, 7, 26),
          seq: 1,
          updatedAt: DateTime.utc(2026, 7, 26),
        ));
    await log.info('push_batch_sent', {'batch_no': 1, 'records': 1});

    final text = await service.asText();

    expect(text, isNot(contains('Dawakin')));
    expect(text, isNot(contains('08031234567')));
    expect(text, contains('push_batch_sent'));
  });

  test('what the copy button shows is exactly what would be sent', () async {
    // No hidden second channel: the worker can read the bundle before it goes.
    await log.info('sync_run_started');

    final text = await service.asText();
    http.ok(diagnosticsPath, <String, Object?>{});
    await service.send();

    final sent = http.bodies.single;
    expect(jsonDecode(text), containsPair('device_id', sent['device_id']));
    expect((sent['events'] as List).single,
        containsPair('event', 'sync_run_started'));
  });

  test('a successful send clears the pending flag', () async {
    await log.info('sync_run_started');
    http.ok(diagnosticsPath, <String, Object?>{});

    expect(await service.send(), DiagnosticsSendResult.sent);
    expect(await db.kvGet(SyncKeys.diagnosticsPending), '0');
    expect((await log.recent()).first.event, DiagEvent.diagnosticsSent);
  });

  test('an instance with no diagnostics route says so instead of pretending',
      () async {
    // Sync contract v1 has no diagnostics sink. Reporting "sent" here would be
    // a lie the worker cannot detect, so the result is explicit.
    await log.info('sync_run_started');
    http.fail(diagnosticsPath,
        status: 404, errorCode: 'NOT_FOUND');

    expect(await service.send(), DiagnosticsSendResult.unsupported);
    // Not retried forever: no amount of waiting adds a route.
    expect(await db.kvGet(SyncKeys.diagnosticsPending), '0');
    expect((await log.recent()).first.event,
        DiagEvent.diagnosticsSendUnsupported);
  });

  test('a send with no signal stays pending, so the worker need not remember',
      () async {
    await log.info('sync_run_started');
    http.offline(diagnosticsPath);

    expect(await service.send(), DiagnosticsSendResult.offline);
    expect(await db.kvGet(SyncKeys.diagnosticsPending), '1');
  });
}
