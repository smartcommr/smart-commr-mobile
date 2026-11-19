import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_commr/app/di.dart';
import 'package:smart_commr/core/db/app_database.dart';
import 'package:smart_commr/core/diagnostics/diag_log.dart';
import 'package:smart_commr/core/media/attendance_sheet_queue.dart';
import 'package:smart_commr/core/media/media_budget.dart';
import 'package:smart_commr/core/media/media_vault.dart';
import 'package:smart_commr/core/security/secret_store.dart';
import 'package:smart_commr/features/monitoring/presentation/sheet_capture_screen.dart';
import 'package:smart_commr/l10n/gen/app_localizations.dart';

import '../helpers/boot.dart';

/// The capture screen once a sheet is a **bundle of pages** (phase 41).
///
/// The form this was measured against — `1.1.9 Dambam WDC Deployment` — is 160 payees
/// over sixteen continuation sheets of one activity. Sixteen "Waiting to send" rows is
/// not a sentence a worker can act on; "the register, 3 pages, waiting" is. So what is
/// pinned here is what the worker actually sees and can do:
///
///   * pages are grouped into the **sheet** they belong to, and counted;
///   * a page can be moved while the sheet is still on the phone, and **not after** —
///     once it is handed in, the server's numbering is what the reviewer's page rail
///     counts from, and renumbering here would disagree with it;
///   * a handed-in sheet says so, and still accepts more pages, because a late page is
///     appended to the record rather than parked as a second sheet.
void main() {
  late AppDatabase db;
  late Directory tmp;
  late AttendanceSheetQueue sheets;

  // Booted through the composition root like every other widget test here, rather
  // than by hand. The first version of this file registered two singletons into a
  // bare GetIt and hung: the screen comes up inside the real DI graph, and standing
  // up half of it is not a smaller version of that — it is a different program.
  setUp(() async {
    await configureReadyDevice();
    db = getIt<AppDatabase>();
    tmp = await Directory.systemTemp.createTemp('commr_capture_widget');
    final vault = MediaVault(storage: InMemorySecretStore(), root: tmp);
    final budget = MediaBudget(db, vault, DiagLog(db), budgetBytes: 20 * 1000 * 1000);
    sheets = AttendanceSheetQueue(db, vault, DiagLog(db), budget);
    if (getIt.isRegistered<MediaBudget>()) getIt.unregister<MediaBudget>();
    getIt.registerSingleton<MediaBudget>(budget);
    if (getIt.isRegistered<AttendanceSheetQueue>()) getIt.unregister<AttendanceSheetQueue>();
    getIt.registerSingleton<AttendanceSheetQueue>(sheets);
  });

  tearDown(() async {
    await getIt.reset();
    if (await tmp.exists()) await tmp.delete(recursive: true);
  });

  /// A held page, written straight in. The picker cannot run under a widget test, and
  /// what is under test here is the list rather than the camera.
  ///
  /// **Inside `runAsync`**, because a drift insert and a file write are real async I/O
  /// and a `testWidgets` body runs under a fake clock that never advances them. Miss
  /// this and the test hangs before it reaches its first line — which it did, for
  /// longer than it should have, until `storage_screen_test`'s note on the same trap
  /// was re-read.
  Future<void> holdPage(
    WidgetTester tester, {
    required String sha,
    required String bundle,
    required int page,
    String state = MediaUploadState.pending,
    String? parkedRecordId,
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
              'activity_title': 'Deployment of WDC',
              kParkPathKey: kParkAttendanceSheet,
              kBundleKey: bundle,
              kPageKey: page,
            })),
            parkedRecordId: Value(parkedRecordId),
          ));
      // The screen asks the filesystem whether each page's bytes are still there, so a
      // page with no file reads as pruned and its size line goes quiet.
      await File('${tmp.path}/$sha.bin').writeAsBytes(List<int>.filled(16, 7));
    });
  }

  /// `runAsync` is load-bearing, not decoration — the same trap `storage_screen_test`
  /// documents. The screen's `_load()` awaits `File.exists()` per page and a drift
  /// query, both real async I/O, and a `testWidgets` fake-async zone never advances
  /// them: without this the futures never complete, the list stays empty, and
  /// `pumpAndSettle` waits forever. The symptom is a test that **hangs rather than
  /// fails**, which cost a few minutes here before the precedent was re-read.
  Future<void> pump(WidgetTester tester) async {
    await tester.runAsync(() async {
      await tester.pumpWidget(const MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: SheetCaptureScreen(activityTitle: 'Deployment of WDC', communityId: 'community-1'),
      ));
      // Long enough for a few `stat` calls on a temp directory.
      await Future<void>.delayed(const Duration(milliseconds: 200));
    });
    await tester.pump();
  }

  /// Taps and lets the reorder's real writes run, for the same reason.
  Future<void> tapAndSettle(WidgetTester tester, Finder target) async {
    await tester.runAsync(() async {
      await tester.tap(target);
      await Future<void>.delayed(const Duration(milliseconds: 200));
    });
    await tester.pump();
  }

  testWidgets('pages are grouped into the sheet they belong to, and counted',
      (tester) async {
    final bundle = newBundleId();
    for (var page = 1; page <= 3; page++) {
      await holdPage(tester, sha: 'sha-$page', bundle: bundle, page: page);
    }

    await pump(tester);

    // One card for the sheet, saying how many pages it holds — not three identical
    // rows saying nothing about the sheet.
    expect(find.text('3 pages'), findsOneWidget);
    expect(find.text('Page 1 · Waiting to send'), findsOneWidget);
    expect(find.text('Page 3 · Waiting to send'), findsOneWidget);
  });

  testWidgets('two sheets are two cards', (tester) async {
    await holdPage(tester, sha: 'a1', bundle: 'bundle-a', page: 1);
    await holdPage(tester, sha: 'a2', bundle: 'bundle-a', page: 2);
    await holdPage(tester, sha: 'b1', bundle: 'bundle-b', page: 1);

    await pump(tester);

    expect(find.text('2 pages'), findsOneWidget);
    expect(find.text('1 page'), findsOneWidget);
  });

  testWidgets('a page can be moved while the sheet is still on the phone',
      (tester) async {
    final bundle = newBundleId();
    await holdPage(tester, sha: 'first', bundle: bundle, page: 1);
    await holdPage(tester, sha: 'second', bundle: bundle, page: 2);

    await pump(tester);
    // Page 1 has no "earlier" and page 2 has no "later", so exactly one of each is
    // offered across the pair.
    await tapAndSettle(tester, find.byTooltip('Move this page later').first);

    final ordered = await tester.runAsync(() => sheets.pagesOfBundle(bundle));
    expect(ordered!.map((row) => row.sha256), ['second', 'first']);
  });

  testWidgets('a handed-in sheet says so and offers no reordering', (tester) async {
    final bundle = newBundleId();
    await holdPage(tester,
        sha: 'gone-1', bundle: bundle, page: 1, state: MediaUploadState.parked, parkedRecordId: 'extract-1');
    await holdPage(tester,
        sha: 'gone-2', bundle: bundle, page: 2, state: MediaUploadState.parked, parkedRecordId: 'extract-1');

    await pump(tester);

    expect(find.text('Page 1 · Handed in'), findsOneWidget);
    // The server's numbering is what the reviewer's page rail counts from now on, so
    // the phone must not renumber behind it.
    expect(find.byTooltip('Move this page later'), findsNothing);
    expect(find.byTooltip('Move this page earlier'), findsNothing);
  });

  testWidgets('a sheet with one page that could not be sent says so', (tester) async {
    final bundle = newBundleId();
    await holdPage(tester, sha: 'ok-1', bundle: bundle, page: 1);
    await holdPage(tester, sha: 'bad-2', bundle: bundle, page: 2, state: MediaUploadState.needsAttention);

    await pump(tester);

    // The sheet's own line reports the trouble, and the page names itself — on a
    // sixteen-page bundle "something failed" is not actionable.
    expect(find.textContaining('This could not be sent'), findsWidgets);
    expect(find.text('Page 2 · This could not be sent'), findsOneWidget);
  });

  testWidgets('the empty screen still invites the first photograph', (tester) async {
    await pump(tester);

    expect(find.text('No photographs yet'), findsOneWidget);
    // No sheet under way, so the button is the original invitation rather than
    // "Photograph page 1", which would imply pages already taken.
    expect(find.text('Photograph the sheet'), findsOneWidget);
    expect(find.text('Start a new sheet'), findsNothing);
  });
}
