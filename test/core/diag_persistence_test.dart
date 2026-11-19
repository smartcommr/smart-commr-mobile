import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_commr/core/db/app_database.dart';
import 'package:smart_commr/core/diagnostics/diag_log.dart';

/// Does a diagnostics entry that carries a **detail map** actually survive on
/// a real database? (M-NFR-005, BUILD_PLAN 5.9.)
///
/// `sync_plumbing_test.dart` already asserts this and passes — over
/// `NativeDatabase.memory()`. On the device the same write appears to vanish:
/// a clean run produced `sync_skipped_offline` (no detail) every time and
/// `sync_run_started` (detail) never, though `_run()` writes the second
/// immediately before the first. `DiagLog._write` swallows every exception
/// (`on Object { return; }`) so the failure is silent by construction.
///
/// This exists to find which axis of "real database" matters: a file instead
/// of memory, or the background isolate the app actually runs its queries in
/// (`NativeDatabase.createInBackground`, per `_openEncrypted`). SQLCipher
/// itself cannot be reached from a VM test — if both cases below pass, the
/// cause is the cipher layer and only a device can show it.
void main() {
  late Directory dir;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('commr-diag');
  });

  tearDown(() async {
    if (dir.existsSync()) await dir.delete(recursive: true);
  });

  Future<void> checkRoundTrip(AppDatabase db) async {
    final log = DiagLog(db);

    await log.info('sync_run_started', {'queue_depth': 2});
    await log.info('sync_skipped_offline');

    final entries = await log.recent();
    final events = entries.map((e) => e.event).toList();

    expect(events, contains('sync_skipped_offline'),
        reason: 'the detail-free entry is the control');
    expect(events, contains('sync_run_started'),
        reason: 'an entry carrying measurements must persist too — this is '
            'the one that vanishes on the device');

    final started = entries.firstWhere((e) => e.event == 'sync_run_started');
    expect(started.detailJson, contains('"queue_depth":2'));
  }

  test('a detail-bearing entry survives on a file-backed database', () async {
    final db = AppDatabase.forTesting(
        NativeDatabase(File('${dir.path}/diag_file.db')));
    addTearDown(db.close);
    await checkRoundTrip(db);
  });

  test('a detail-bearing entry survives over a background isolate', () async {
    // The executor shape the app really uses (`_openEncrypted`), minus the
    // cipher: queries cross an isolate boundary, so anything that fails to
    // serialise fails here and nowhere else.
    final db = AppDatabase.forTesting(
        NativeDatabase.createInBackground(File('${dir.path}/diag_bg.db')));
    addTearDown(db.close);
    await checkRoundTrip(db);
  });

  test('a store that cannot accept writes is reported, not hidden', () async {
    // The property that was missing, and the reason the real bug survived a
    // day: `_write` swallows every exception so a sync run can never die of
    // diagnostics. Correct — but a buffer that fails silently is *trusted*,
    // and a log missing exactly its useful lines reads as a quiet device.
    //
    // So the swallow stays and the failure is now countable, and loud in
    // debug. A closed database stands in for whatever the device is really
    // doing to detail-bearing inserts.
    final db = AppDatabase.forTesting();
    addTearDown(db.close);
    final log = DiagLog(db);
    // Dropping the table is a deterministic stand-in, and close to the real
    // suspicion: the insert fails at the storage layer, not in Dart.
    await db.customStatement('DROP TABLE diag_entries');

    final reported = <String>[];
    final previous = FlutterError.onError;
    FlutterError.onError = (details) => reported.add('${details.exception}');
    addTearDown(() => FlutterError.onError = previous);

    await log.info('sync_run_started', {'queue_depth': 2});

    expect(log.droppedWrites, 1, reason: 'the drop is counted');
    expect(log.lastDropError, isNotNull);
    expect(reported, hasLength(1),
        reason: 'and reported, so it reaches the console and any onError hook');

    // Still swallowed: the caller must not learn about it by exception.
    await expectLater(log.info('sync_skipped_offline'), completes);
    expect(log.droppedWrites, 2);
  });
}
