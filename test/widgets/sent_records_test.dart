import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_commr/app/di.dart';
import 'package:smart_commr/core/constants/submission_state.dart';
import 'package:smart_commr/core/db/app_database.dart';
import 'package:smart_commr/core/sync/sent_record_purger.dart';
import 'package:smart_commr/features/my_work/presentation/sent_record_screen.dart';
import 'package:smart_commr/features/settings/storage_screen.dart';
import 'package:smart_commr/l10n/gen/app_localizations.dart';

import '../helpers/boot.dart';

/// Mobile Phase 28 on screen: a sent record opens read-only, and Settings →
/// Storage clears the approved ones after asking.
void main() {
  late AppDatabase db;

  setUp(() async {
    await configureReadyDevice();
    db = getIt<AppDatabase>();
  });
  tearDown(() => getIt.reset());

  Future<void> sent(String id, {String state = 'approved'}) async {
    final now = DateTime.utc(2026, 10, 12);
    await db.into(db.submissions).insert(SubmissionsCompanion.insert(
          id: id,
          toolCode: 'mob05_stakeholder',
          formVersion: 1,
          payloadJson: jsonEncode({'name': 'Malam Sani'}),
          state: state,
          capturedAt: now,
          seq: 1,
          updatedAt: now,
          projectId: const Value('p1'),
        ));
  }

  Widget app(Widget home) => MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: home,
      );

  testWidgets('a sent record shows its answers with nothing to edit',
      (tester) async {
    await tester.runAsync(() async {
      await db.into(db.formSchemas).insert(FormSchemasCompanion.insert(
            code: 'mob05_stakeholder',
            version: 1,
            schemaJson: File(
              'test/golden/rendering/documents/mob05_stakeholder.v1.json',
            ).readAsStringSync(),
            receivedAt: DateTime.now(),
          ));
      await sent('s1', state: SubmissionState.underReview.name);
      await tester.pumpWidget(app(const SentRecordScreen(submissionId: 's1')));
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });
    await tester.pumpAndSettle();
    final l10n = await AppLocalizations.delegate.load(const Locale('en'));

    expect(find.text('Malam Sani'), findsOneWidget);
    expect(find.text(l10n.reviewChange), findsNothing);
    expect(find.text(l10n.statusInReview), findsOneWidget);
  });

  testWidgets('Storage clears approved records only after confirming',
      (tester) async {
    await tester.runAsync(() async {
      await sent('done');
      await sent('waiting', state: SubmissionState.underReview.name);
      await tester.pumpWidget(app(const StorageScreen()));
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });
    await tester.pump();
    final l10n = await AppLocalizations.delegate.load(const Locale('en'));

    await tester.scrollUntilVisible(
        find.byKey(const ValueKey('storage-sent-clear')), 200);
    await tester.tap(find.byKey(const ValueKey('storage-sent-clear')));
    await tester.pumpAndSettle();
    expect(find.text(l10n.storageSentClearTitle), findsOneWidget);

    await tester.runAsync(() async {
      await tester.tap(find.byKey(const ValueKey('storage-sent-clear-confirm')));
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });
    await tester.pump();

    final left = await tester.runAsync(() => db.select(db.submissions).get());
    expect([for (final s in left!) s.id], ['waiting']);
    expect(find.text(l10n.storageSentCleared(1)), findsOneWidget);
  });

  testWidgets('the auto-clear choice is remembered', (tester) async {
    await tester.runAsync(() async {
      await tester.pumpWidget(app(const StorageScreen()));
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });
    await tester.pump();
    final l10n = await AppLocalizations.delegate.load(const Locale('en'));

    final dropdown = find.byKey(const ValueKey('storage-sent-retention'));
    await tester.scrollUntilVisible(dropdown, 200);
    await tester.tap(dropdown);
    await tester.pumpAndSettle();
    await tester.tap(find.text(l10n.storageSentDays(7)).last);
    await tester.pumpAndSettle();

    expect(getIt<SentRecordPurger>().retentionDays, 7);
  });
}
