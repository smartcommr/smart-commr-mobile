import 'dart:io';
import 'dart:typed_data';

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
import 'package:smart_commr/features/settings/storage_screen.dart';
import 'package:smart_commr/l10n/gen/app_localizations.dart';

import '../helpers/boot.dart';

/// Settings → Storage (BUILD_PLAN 11.3, M-DATA-005, FR-M-030).
///
/// The unit tests in `test/core/media_budget_test.dart` prove the arithmetic and
/// the refusal. What is left, and what only a widget test can settle, is that a
/// worker pressing **Free up space** actually sees the number move — the whole
/// feature is a figure and a button, and a button that silently does nothing is
/// the failure this project has chased more than once.
void main() {
  late AppDatabase db;
  late Directory tmp;
  late MediaVault vault;
  late MediaBudget budget;
  late AttendanceSheetQueue queue;

  setUp(() async {
    await configureReadyDevice();
    db = getIt<AppDatabase>();
    tmp = await Directory.systemTemp.createTemp('commr_storage_widget');
    vault = MediaVault(storage: InMemorySecretStore(), root: tmp);
    // A 20 MB ceiling, and the unit matters: the screen reports whole MB, so a
    // 20 KB budget renders as "0.0 MB of 0 MB" and every assertion about the
    // figure moving is vacuous. First attempt here did exactly that and passed
    // for the wrong reason on the second half of the test.
    budget = MediaBudget(db, vault, DiagLog(db), budgetBytes: 20 * 1000 * 1000);
    queue = AttendanceSheetQueue(db, vault, DiagLog(db), budget);
    if (getIt.isRegistered<MediaBudget>()) getIt.unregister<MediaBudget>();
    getIt.registerSingleton<MediaBudget>(budget);
  });

  tearDown(() async {
    await getIt.reset();
    if (await tmp.exists()) await tmp.delete(recursive: true);
  });

  Uint8List bytesOf(int n, [int seed = 5]) =>
      Uint8List.fromList(List<int>.generate(n, (i) => (i * seed) % 256));

  Future<void> parkedSheet(int length, int seed) async {
    final result = await queue.queueSheet(
        bytes: bytesOf(length, seed), activityTitle: 'Ward $seed');
    await (db.update(db.mediaIndexEntries)
          ..where((t) => t.sha256.equals(result.sha256!)))
        .write(const MediaIndexEntriesCompanion(
            uploadState: Value(MediaUploadState.parked)));
  }

  /// Pumps the screen and waits for its **real** file I/O to finish.
  ///
  /// `runAsync` is load-bearing, not decoration. The budget deliberately measures
  /// files on disk rather than trusting the row's byte count, so `_load()` awaits
  /// `File.exists()` and `File.length()` — real async I/O, which a `testWidgets`
  /// fake-async zone never advances. Without `runAsync` the future never
  /// completes, `_usage` stays null, the screen keeps showing its
  /// `CircularProgressIndicator`, and `pumpAndSettle` waits on an animation that
  /// runs forever. The symptom is a test that hangs rather than fails, which is
  /// the same trap Phase 3B hit with `rootBundle` and Phase 5 hit awaiting a real
  /// isolate under a fake clock.
  Future<void> pump(WidgetTester tester) async {
    await tester.runAsync(() async {
      await tester.pumpWidget(const MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: StorageScreen(),
      ));
      // Long enough for a few `stat` calls on a temp directory.
      await Future<void>.delayed(const Duration(milliseconds: 200));
    });
    await tester.pump();
  }

  /// Taps a button and lets its real I/O run, for the same reason.
  Future<void> tapAndSettle(WidgetTester tester, String label) async {
    await tester.runAsync(() async {
      await tester.tap(find.text(label));
      await Future<void>.delayed(const Duration(milliseconds: 200));
    });
    await tester.pump();
  }

  String l10nOf(WidgetTester tester, String Function(AppLocalizations) pick) =>
      pick(AppLocalizations.of(tester.element(find.byType(StorageScreen))));

  testWidgets('shows what is used, and frees it when asked', (tester) async {
    // Inside `runAsync` as well: queueing writes real files through the vault,
    // which is the same fake-async problem as the screen's own load.
    await tester.runAsync(() async {
      await parkedSheet(3 * 1000 * 1000, 1);
      await parkedSheet(3 * 1000 * 1000, 2);
    });

    await pump(tester);

    // The figure is keyed because "0.0" and "8.2" are both plausible-looking
    // text; an unkeyed match on a number would pass for the wrong reason.
    final used = tester.widget<Text>(find.byKey(const ValueKey('storage-used')));
    expect(used.data, contains('20')); // …of 20 MB, the injected ceiling
    // ~6 MB of real, encrypted files — so the figure has to be non-zero *before*
    // the prune, or the assertion after it proves nothing.
    expect(used.data, isNot(startsWith('0.0')));

    await tapAndSettle(tester, l10nOf(tester, (l) => l.storageFreeSpace));

    // Both files gone, so the figure has to have moved to zero. This is the
    // assertion the feature exists for.
    final after = tester.widget<Text>(find.byKey(const ValueKey('storage-used')));
    expect(after.data, startsWith('0.0'));
    expect(tmp.listSync(recursive: true).whereType<File>(), isEmpty);
    // The rows survive — they are the dedup keys — and the screen says so rather
    // than reporting the photographs as gone.
    final rows = await tester
        .runAsync(() => db.select(db.mediaIndexEntries).get());
    expect(rows, hasLength(2));
  });

  testWidgets('a sheet still on its way is not offered up', (tester) async {
    // Queued but never parked: the uploader still needs these bytes.
    await tester.runAsync(() => queue.queueSheet(
        bytes: bytesOf(3 * 1000 * 1000, 9), activityTitle: 'Waiting'));

    await pump(tester);
    await tapAndSettle(tester, l10nOf(tester, (l) => l.storageFreeSpace));

    expect(tmp.listSync(recursive: true).whereType<File>(), hasLength(1));
    // And the worker is told why nothing happened, rather than left with a
    // button that appears broken.
    expect(find.text(l10nOf(tester, (l) => l.storageNothingToFree)),
        findsOneWidget);
  });
}
