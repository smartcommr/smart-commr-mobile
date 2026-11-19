import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_commr/app/di.dart';
import 'package:smart_commr/env/build_config.dart';
import 'package:smart_commr/features/settings/about_screen.dart';
import 'package:smart_commr/l10n/gen/app_localizations.dart';

import '../helpers/boot.dart';

/// Settings → About (BUILD_PLAN 11.6).
///
/// Two facts and one obligation. The facts are what a supervisor asks for over
/// the phone; the obligation is the open-source attribution a redistributing
/// deployer owes (SAD P-ADR-002).
void main() {
  setUp(configureReadyDevice);
  tearDown(getIt.reset);

  Future<void> pump(WidgetTester tester) async {
    await tester.pumpWidget(const MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: AboutScreen(),
    ));
    await tester.pumpAndSettle();
  }

  testWidgets('shows the version and the instance it talks to', (tester) async {
    await pump(tester);

    expect(
      tester.widget<SelectableText>(find.byKey(const ValueKey('about-version'))).data,
      BuildConfig.appVersion,
    );
    // `configureReadyDevice` provisions against this URL, so the screen has to be
    // reading the real ServerConfig rather than a placeholder.
    expect(
      tester
          .widget<SelectableText>(find.byKey(const ValueKey('about-instance')))
          .data,
      'https://test.local',
    );
  });

  testWidgets('opens the licence page, which is the 12.5 audit surface',
      (tester) async {
    await pump(tester);

    final l10n = AppLocalizations.of(tester.element(find.byType(AboutScreen)));
    await tester.tap(find.text(l10n.aboutLicences));
    await tester.pumpAndSettle();

    // Flutter's own page, populated from `LicenseRegistry` — so this asserts the
    // route opens, not that Flutter works. The value is that the tap is wired at
    // all: a licences row that does nothing would be an attribution obligation
    // silently unmet.
    expect(find.byType(LicensePage), findsOneWidget);
  });
}
