import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:smart_commr/app/app.dart';
import 'package:smart_commr/app/di.dart';
import 'package:smart_commr/core/db/app_database.dart';
import 'package:smart_commr/core/security/secret_store.dart';
import 'package:smart_commr/core/services/connectivity_service.dart';

import '../helpers/fakes.dart';

void main() {
  setUp(() => getIt.reset());

  Future<FakeConnectivity> bootFirstRun({required bool online}) async {
    SharedPreferences.setMockInitialValues({}); // generic build, no preset
    await configureDependencies(database: AppDatabase.forTesting);
    // Platform-channel-backed services can't run under flutter_test.
    final connectivity = FakeConnectivity(online: online);
    getIt
      ..unregister<ConnectivityService>()
      ..registerSingleton<ConnectivityService>(connectivity)
      ..unregister<SecretStore>()
      ..registerSingleton<SecretStore>(InMemorySecretStore());
    return connectivity;
  }

  testWidgets(
      'first run walks server setup → login, with the blocking offline '
      'explainer until connectivity appears', (tester) async {
    final connectivity = await bootFirstRun(online: false);

    await tester.pumpWidget(const SmartCommrApp());
    await tester.pumpAndSettle();

    // Stage: needsServer.
    expect(find.text('Connect to your organization'), findsOneWidget);

    await tester.enterText(find.byType(TextField), 'commr.my-org.ng');
    await tester.tap(find.text('Continue'));
    await tester.pumpAndSettle();

    // Stage: needsLogin — but offline, so the blocking explainer shows
    // (FR-M-001: first sign-in is the app's only online-required moment).
    expect(find.text('First sign-in needs internet'), findsOneWidget);
    expect(find.text('Sign in'), findsNothing);

    // Signal arrives → the form replaces the explainer instantly.
    connectivity.setOnline(true);
    await tester.pumpAndSettle();
    expect(find.text('Email'), findsOneWidget);
    expect(find.text('Password'), findsOneWidget);
    expect(find.widgetWithText(FilledButton, 'Sign in'), findsOneWidget);
  });

  testWidgets('an invalid server address is rejected in plain language',
      (tester) async {
    await bootFirstRun(online: true);

    await tester.pumpWidget(const SmartCommrApp());
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField), 'not a url at all');
    await tester.tap(find.text('Continue'));
    await tester.pumpAndSettle();

    expect(
        find.text('That address does not look right. Check it and try again.'),
        findsOneWidget);
    expect(find.text('Connect to your organization'), findsOneWidget);
  });

  group('the plaintext advisory (12.5)', () {
    /// Android will not raise this and cannot: `dart:io`'s sockets do not
    /// consult NetworkSecurityPolicy, so `usesCleartextTraffic` — denied by
    /// default at this targetSdk — has no bearing on the app's own traffic. A
    /// handset will sync household data over plain HTTP and the platform stays
    /// silent, so the app is the only thing that can mention it.
    const advisory = 'This address is not encrypted. Anything this phone sends '
        'could be read on the way. Use https:// unless someone has asked you to '
        'test.';

    testWidgets('appears for an http:// address', (tester) async {
      await bootFirstRun(online: true);
      await tester.pumpWidget(const SmartCommrApp());
      await tester.pumpAndSettle();

      await tester.enterText(find.byType(TextField), 'http://commr.my-org.ng');
      await tester.pumpAndSettle();

      expect(find.text(advisory), findsOneWidget);

      // Advisory, not a refusal. `http` is deliberately still accepted for
      // local development against docker-dev, and a first-run screen that
      // blocked it outright would break the pilot's own setup.
      await tester.tap(find.text('Continue'));
      await tester.pumpAndSettle();
      expect(find.text('Connect to your organization'), findsNothing);
    });

    testWidgets('stays away for a bare domain, which normalizes to https',
        (tester) async {
      await bootFirstRun(online: true);
      await tester.pumpWidget(const SmartCommrApp());
      await tester.pumpAndSettle();

      // The load-bearing case: the advisory is read through
      // `ServerConfig.normalize`, not by looking for the substring "http://".
      // A bare domain becomes **https** — flagging it would train everyone to
      // ignore the warning, which is worse than not having one.
      await tester.enterText(find.byType(TextField), 'commr.my-org.ng');
      await tester.pumpAndSettle();
      expect(find.text(advisory), findsNothing);

      await tester.enterText(find.byType(TextField), 'https://commr.my-org.ng');
      await tester.pumpAndSettle();
      expect(find.text(advisory), findsNothing);
    });

    testWidgets('stays away while the address is still unusable',
        (tester) async {
      await bootFirstRun(online: true);
      await tester.pumpWidget(const SmartCommrApp());
      await tester.pumpAndSettle();

      // Half-typed input should not accuse anyone of anything; the
      // invalid-address error is already the right message for this state.
      await tester.enterText(find.byType(TextField), 'http://');
      await tester.pumpAndSettle();
      expect(find.text(advisory), findsNothing);
    });
  });
}
