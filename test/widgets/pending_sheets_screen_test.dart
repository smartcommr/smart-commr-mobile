import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_commr/app/di.dart';
import 'package:smart_commr/core/db/app_database.dart';
import 'package:smart_commr/core/diagnostics/diag_log.dart';
import 'package:smart_commr/core/l10n/hausa_fallback_delegates.dart';
import 'package:smart_commr/core/media/attendance_sheet_queue.dart';
import 'package:smart_commr/core/media/media_budget.dart';
import 'package:smart_commr/core/media/media_vault.dart';
import 'package:smart_commr/core/security/secret_store.dart';
import 'package:smart_commr/features/monitoring/presentation/pending_sheets_screen.dart';
import 'package:smart_commr/l10n/gen/app_localizations.dart';

import '../helpers/boot.dart';

/// The photographs screen: every sheet the server has not received, from the More
/// tab, with a way to send one — or all of them — without reopening the form it was
/// photographed in.
///
/// What is pinned:
///
///   * a waiting sheet and a stranded one both appear, grouped as sheets, and a
///     handed-in one does not — the server has that, and mixing it in would make a
///     worker read every card to find the one that matters;
///   * "Send now" on a stranded sheet puts it back to `pending` with a fresh count,
///     which is what makes the uploader pick it up again (`drain` skips `attention`);
///   * "Send all now" also clears a merely *deferred* sheet's `nextAttemptAt` — a
///     worker pressing it means now, not "when the backoff ladder says";
///   * nothing to show reads as done, not as a blank list.
void main() {
  late AppDatabase db;
  late Directory tmp;
  late AttendanceSheetQueue sheets;

  setUp(() async {
    await configureReadyDevice();
    db = getIt<AppDatabase>();
    tmp = await Directory.systemTemp.createTemp('commr_pending_widget');
    final vault = MediaVault(storage: InMemorySecretStore(), root: tmp);
    final budget = MediaBudget(db, vault, DiagLog(db), budgetBytes: 20 * 1000 * 1000);
    sheets = AttendanceSheetQueue(db, vault, DiagLog(db), budget);
    if (getIt.isRegistered<MediaBudget>()) getIt.unregister<MediaBudget>();
    getIt.registerSingleton<MediaBudget>(budget);
    if (getIt.isRegistered<AttendanceSheetQueue>()) getIt.unregister<AttendanceSheetQueue>();
    getIt.registerSingleton<AttendanceSheetQueue>(sheets);
    if (getIt.isRegistered<MediaVault>()) getIt.unregister<MediaVault>();
    getIt.registerSingleton<MediaVault>(vault);
  });

  tearDown(() async {
    await getIt.reset();
    if (await tmp.exists()) await tmp.delete(recursive: true);
  });

  /// A held page, written straight in — inside `runAsync`, because a drift insert and
  /// a file write are real I/O the fake clock never advances (the trap
  /// `sheet_capture_bundle_test` documents).
  Future<void> holdPage(
    WidgetTester tester, {
    required String sha,
    required String bundle,
    required int page,
    String title = 'Deployment of WDC',
    String parkPath = kParkAttendanceSheet,
    String state = MediaUploadState.pending,
    int attemptCount = 0,
    DateTime? nextAttemptAt,
    String? lastError,
    String? parkedRecordId,
    bool onDisk = true,
  }) async {
    await tester.runAsync(() async {
      await db.into(db.mediaIndexEntries).insert(MediaIndexEntriesCompanion.insert(
            sha256: sha,
            path: '${tmp.path}/$sha.bin',
            kind: kMediaKindPhoto,
            uploadState: state,
            bytes: 200 * 1024,
            createdAt: DateTime.now().add(Duration(seconds: page)),
            contextJson: Value(jsonEncode({
              'activity_title': title,
              kParkPathKey: parkPath,
              kBundleKey: bundle,
              kPageKey: page,
            })),
            attemptCount: Value(attemptCount),
            nextAttemptAt: Value(nextAttemptAt),
            lastError: Value(lastError),
            parkedRecordId: Value(parkedRecordId),
          ));
      // Too short to be a real ciphertext, so the vault reads it as absent and the
      // card shows its placeholder rather than handing junk to the image codec.
      if (onDisk) await File('${tmp.path}/$sha.bin').writeAsBytes(List<int>.filled(16, 7));
    });
  }

  Future<void> pump(WidgetTester tester) async {
    await tester.runAsync(() async {
      await tester.pumpWidget(const MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: PendingSheetsScreen(),
      ));
      await Future<void>.delayed(const Duration(milliseconds: 250));
    });
    await tester.pump();
  }

  Future<void> tapAndSettle(WidgetTester tester, Finder target) async {
    await tester.runAsync(() async {
      await tester.tap(target);
      await Future<void>.delayed(const Duration(milliseconds: 250));
    });
    await tester.pump();
  }

  Future<MediaIndexEntry> rowFor(String sha) async => (await mediaRowFor(db, sha))!;

  testWidgets('waiting and stranded sheets are listed as sheets; handed-in ones are not', (tester) async {
    final waiting = newBundleId();
    final stranded = newBundleId();
    final done = newBundleId();
    for (var page = 1; page <= 3; page++) {
      await holdPage(tester, sha: 'w-$page', bundle: waiting, page: page, title: 'Dambam register');
    }
    await holdPage(
      tester,
      sha: 's-1',
      bundle: stranded,
      page: 1,
      title: 'Gatekeepers training',
      parkPath: kParkPaymentSheet,
      state: MediaUploadState.needsAttention,
      attemptCount: 6,
      lastError: 'No published schema for mon04_attendance v2.',
    );
    await holdPage(tester, sha: 'd-1', bundle: done, page: 1, title: 'Handed in already', state: MediaUploadState.parked, parkedRecordId: 'srv-1');
    await pump(tester);

    expect(find.text('Dambam register'), findsOneWidget);
    expect(find.text('Gatekeepers training'), findsOneWidget);
    expect(find.text('Handed in already'), findsNothing);
    // Grouped: three pages, one card.
    expect(find.textContaining('3 pages'), findsOneWidget);
    // The payment sheet says so, so a worker can tell the two registers apart.
    expect(find.text('Payment sheet'), findsOneWidget);
    // Every sheet still here can be sent, waiting or not.
    expect(find.byKey(ValueKey('pending-send-$waiting')), findsOneWidget);
    expect(find.byKey(ValueKey('pending-send-$stranded')), findsOneWidget);
    expect(find.byKey(const ValueKey('pending-send-all')), findsOneWidget);
  });

  testWidgets('Send now revives a stranded sheet', (tester) async {
    final stranded = newBundleId();
    await holdPage(
      tester,
      sha: 's-1',
      bundle: stranded,
      page: 1,
      state: MediaUploadState.needsAttention,
      attemptCount: 6,
      lastError: 'refused',
    );
    await pump(tester);

    await tapAndSettle(tester, find.byKey(ValueKey('pending-send-$stranded')));

    final row = await tester.runAsync(() => rowFor('s-1'));
    expect(row!.uploadState, MediaUploadState.pending);
    expect(row.attemptCount, 0);
    expect(row.lastError, isNull);
  });

  testWidgets('Send all now clears a deferred sheet as well as reviving a stranded one', (tester) async {
    final deferred = newBundleId();
    final stranded = newBundleId();
    await holdPage(
      tester,
      sha: 'd-1',
      bundle: deferred,
      page: 1,
      attemptCount: 3,
      nextAttemptAt: DateTime.now().add(const Duration(minutes: 25)),
    );
    await holdPage(tester, sha: 's-1', bundle: stranded, page: 1, state: MediaUploadState.needsAttention, attemptCount: 6);
    await pump(tester);

    await tapAndSettle(tester, find.byKey(const ValueKey('pending-send-all')));

    final d = await tester.runAsync(() => rowFor('d-1'));
    final s = await tester.runAsync(() => rowFor('s-1'));
    expect(d!.nextAttemptAt, isNull);
    expect(d.attemptCount, 0);
    expect(s!.uploadState, MediaUploadState.pending);
  });

  testWidgets('a sheet whose bytes are gone says so and offers no send', (tester) async {
    final gone = newBundleId();
    await holdPage(tester, sha: 'g-1', bundle: gone, page: 1, onDisk: false);
    await pump(tester);

    expect(find.textContaining('no longer on this phone'), findsOneWidget);
    expect(find.byKey(ValueKey('pending-send-$gone')), findsNothing);
  });

  testWidgets('Discard removes a sheet the server will never take, after asking', (tester) async {
    // norm-dev, 2026-09-23: a payment sheet filed as "Action plan" with no row
    // picked was refused at hand-in, and "Send now" could only ask again.
    final refused = newBundleId();
    await holdPage(
      tester,
      sha: 'r-1',
      bundle: refused,
      page: 1,
      parkPath: kParkPaymentSheet,
      state: MediaUploadState.needsAttention,
      attemptCount: 1,
      lastError: 'Pick the plan row this activity comes from, or mark the activity as unplanned.',
    );
    await pump(tester);

    // Cancel keeps it.
    await tapAndSettle(tester, find.byKey(ValueKey('pending-discard-$refused')));
    expect(find.text('Discard this sheet?'), findsOneWidget);
    await tapAndSettle(tester, find.text('Cancel'));
    expect(await tester.runAsync(() => mediaRowFor(db, 'r-1')), isNotNull);

    await tapAndSettle(tester, find.byKey(ValueKey('pending-discard-$refused')));
    await tapAndSettle(tester, find.byKey(const ValueKey('pending-discard-confirm')));

    expect(await tester.runAsync(() => mediaRowFor(db, 'r-1')), isNull);
    expect(await tester.runAsync(() => File('${tmp.path}/r-1.bin').exists()), isFalse);
    expect(find.text('Every photographed sheet has been handed in.'), findsOneWidget);
  });

  testWidgets('a sheet whose bytes are gone can still be discarded', (tester) async {
    final gone = newBundleId();
    await holdPage(tester, sha: 'g-1', bundle: gone, page: 1, onDisk: false);
    await pump(tester);
    expect(find.byKey(ValueKey('pending-discard-$gone')), findsOneWidget);
  });

  testWidgets('three actions fit a narrow phone in Hausa without overflowing', (tester) async {
    tester.view.physicalSize = const Size(320 * 3, 640 * 3);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    final refused = newBundleId();
    await holdPage(tester, sha: 'h-1', bundle: refused, page: 1, state: MediaUploadState.needsAttention, lastError: 'refused');
    await tester.runAsync(() async {
      await tester.pumpWidget(const MaterialApp(
        locale: Locale('ha'),
        // The app's own list: Flutter ships no `ha` MaterialLocalizations.
        localizationsDelegates: [
          AppLocalizations.delegate,
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
          HausaMaterialLocalizationsDelegate(),
          HausaCupertinoLocalizationsDelegate(),
        ],
        supportedLocales: AppLocalizations.supportedLocales,
        home: PendingSheetsScreen(),
      ));
      await Future<void>.delayed(const Duration(milliseconds: 250));
    });
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(find.text('Watsar'), findsOneWidget);
  });

  testWidgets('nothing held reads as done, not as an empty list', (tester) async {
    await pump(tester);
    expect(find.text('Every photographed sheet has been handed in.'), findsOneWidget);
    expect(find.byKey(const ValueKey('pending-send-all')), findsNothing);
  });
}
