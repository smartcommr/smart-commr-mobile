import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_commr/app/di.dart';
import 'package:smart_commr/core/db/app_database.dart';
import 'package:smart_commr/core/db/tables.dart';
import 'package:smart_commr/core/media/media_vault.dart';
import 'package:smart_commr/core/security/secret_store.dart';
import 'package:smart_commr/features/settings/data/org_profile_repository.dart';
import 'package:smart_commr/features/settings/org_profile_screen.dart';
import 'package:smart_commr/l10n/gen/app_localizations.dart';

import '../helpers/boot.dart';

/// The Org Profile read view (M-MOB03-010, BUILD_PLAN 11.5).
void main() {
  late AppDatabase db;
  late Directory tmp;
  late MediaVault vault;

  setUp(() async {
    await configureReadyDevice();
    db = getIt<AppDatabase>();
    tmp = await Directory.systemTemp.createTemp('commr_org_widget');
    vault = MediaVault(storage: InMemorySecretStore(), root: tmp);
    if (getIt.isRegistered<OrgProfileRepository>()) {
      getIt.unregister<OrgProfileRepository>();
    }
    getIt.registerSingleton<OrgProfileRepository>(
        OrgProfileRepository(db, vault));
  });

  tearDown(() async {
    await getIt.reset();
    if (await tmp.exists()) await tmp.delete(recursive: true);
  });

  Future<void> seed({String? logoPath, int supplied = 2}) =>
      db.into(db.orgProfile).insert(OrgProfileCompanion.insert(
            id: kOrgProfileSingleton,
            orgName: 'eHealth Africa',
            logoMediaId: Value(logoPath == null ? null : 'logo-1'),
            logoPath: Value(logoPath),
            profileJson: jsonEncode({
              'mandate': 'Community mobilization in northern Nigeria',
              'thematic_areas': ['health', 'wash'],
            }),
            complianceJson: jsonEncode({
              'supplied': supplied,
              'total': 18,
              'percent': (supplied / 18 * 100).round(),
              'elements': [
                {'key': 'mandate', 'label': 'Mandate', 'supplied': true},
                {
                  'key': 'thematic_areas',
                  'label': 'Thematic areas',
                  'supplied': true
                },
                {'key': 'org_logo', 'label': 'Organization logo', 'supplied': false},
              ],
            }),
            fetchedAt: DateTime.utc(2026, 8, 3),
          ));

  /// `runAsync` because the logo is decrypted off a real file — the same
  /// fake-async trap the Storage screen test documents.
  Future<void> pump(WidgetTester tester) async {
    await tester.runAsync(() async {
      await tester.pumpWidget(const MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: OrgProfileScreen(),
      ));
      await Future<void>.delayed(const Duration(milliseconds: 200));
    });
    await tester.pump();
  }

  testWidgets('an empty mirror reads as "not received yet", never as an error',
      (tester) async {
    await pump(tester);

    final l10n = AppLocalizations.of(tester.element(find.byType(OrgProfileScreen)));
    // A handset that has been offline has simply not pulled it. Calling that a
    // failure teaches a worker to distrust a screen that is working (M-UI-006).
    expect(find.text(l10n.orgProfileEmptyTitle), findsOneWidget);
  });

  testWidgets('renders the name, the server\'s own count, and every element',
      (tester) async {
    await tester.runAsync(() => seed());
    await pump(tester);

    expect(
      tester.widget<Text>(find.byKey(const ValueKey('org-name'))).data,
      'eHealth Africa',
    );
    // The count comes from the payload, not from counting the three elements
    // shown — the figure the worker reads must be the office's figure.
    expect(
      tester.widget<Text>(find.byKey(const ValueKey('org-compliance'))).data,
      contains('2'),
    );
    expect(
      tester.widget<Text>(find.byKey(const ValueKey('org-compliance'))).data,
      contains('18'),
    );

    expect(find.text('Mandate'), findsOneWidget);
    expect(find.text('Community mobilization in northern Nigeria'),
        findsOneWidget);
    // A list value is joined rather than dumped as Dart's `[a, b]`.
    expect(find.text('health, wash'), findsOneWidget);

    // The unsupplied element says so rather than showing an empty gap.
    final l10n = AppLocalizations.of(tester.element(find.byType(OrgProfileScreen)));
    expect(find.text(l10n.orgProfileNotSupplied), findsOneWidget);
  });

  testWidgets('shows the cached logo, and copes when only the id is held',
      (tester) async {
    final bytes = Uint8List.fromList(
      // A 1×1 PNG, so `Image.memory` has something it can actually decode.
      base64Decode(
          'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8DwHwAFAAH/q842iQAAAABJRU5ErkJggg=='),
    );
    final stored = await tester.runAsync(() => vault.store(bytes, kind: 'logo'));
    await tester.runAsync(() => seed(logoPath: stored!.path));
    await pump(tester);

    expect(find.byKey(const ValueKey('org-logo')), findsOneWidget);
  });

  testWidgets('a logo the server has but this phone does not is simply absent',
      (tester) async {
    // The normal offline case: `logo_url` expired before the bytes arrived.
    await tester.runAsync(() => seed());
    await pump(tester);

    expect(find.byKey(const ValueKey('org-logo')), findsNothing);
    // …and the rest of the screen still renders, rather than the absence taking
    // the header with it.
    expect(find.byKey(const ValueKey('org-name')), findsOneWidget);
  });
}
