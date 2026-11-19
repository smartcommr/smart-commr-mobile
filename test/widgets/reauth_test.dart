import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:smart_commr/app/app.dart';
import 'package:smart_commr/app/di.dart';
import 'package:smart_commr/features/auth/presentation/reauth_screen.dart';

import '../helpers/boot.dart';

/// Signing in again on an established device (BUILD_PLAN 12.1).
///
/// **The defect these cover was found by the P-QA-1 soak, not by a test.** Four
/// captures sat queued on a handset whose session had expired; the sync badge
/// read "Sign in again to send"; every push ran and sent nothing. There was no
/// way to sign in again: `/setup/login` is reachable only via
/// `SessionStage.needsLogin`, `recompute()` returns `ready` for any device whose
/// initial sync is done, and the router sends a ready device away from every
/// `/setup/*` location. No sign-out either. The app asked for something it did
/// not provide, and the queued work could only be freed by a reinstall — which
/// destroys it.
void main() {
  setUp(() async {
    await getIt.reset();
  });

  testWidgets('an established device can reach the re-auth screen',
      (tester) async {
    await configureReadyDevice();
    await tester.pumpWidget(const SmartCommrApp());
    await tester.pumpAndSettle();

    unawaited(getIt<GoRouter>().push('/reauth'));
    await tester.pumpAndSettle();

    expect(find.byType(ReauthScreen), findsOneWidget);
    expect(find.text('Sign in again'), findsWidgets);

    // The sentence a worker actually needs when a phone says work cannot be
    // sent. Asserted because it is the difference between "my day is lost" and
    // "I have to sign in".
    expect(
      find.textContaining('Nothing has been lost'),
      findsOneWidget,
    );
  });

  testWidgets('it is an affordance, not a gate — Back returns to the app',
      (tester) async {
    await configureReadyDevice();
    await tester.pumpWidget(const SmartCommrApp());
    await tester.pumpAndSettle();

    final router = getIt<GoRouter>();
    unawaited(router.push('/reauth'));
    await tester.pumpAndSettle();
    expect(find.byType(ReauthScreen), findsOneWidget);

    // AC-M-SYS-004-A: an established device is never *held* at a sign-in. The
    // worker must be able to walk away and carry on capturing — the records go
    // on waiting, which is what they were already doing.
    router.pop();
    await tester.pumpAndSettle();
    expect(find.byType(ReauthScreen), findsNothing);
  });

  testWidgets('the route is outside /setup, or the redirect would eat it',
      (tester) async {
    await configureReadyDevice();
    await tester.pumpWidget(const SmartCommrApp());
    await tester.pumpAndSettle();

    // This is the whole reason the screen lives at `/reauth`. The router sends a
    // `ready` device away from anything under `/setup`, which is precisely what
    // made the login screen unreachable and left "Sign in again to send" as
    // advice with nothing behind it. A future tidy-up that moves this route
    // under `/setup` for consistency would silently restore the bug, so the
    // location is pinned here with the reason.
    final router = getIt<GoRouter>();
    unawaited(router.push('/setup/login'));
    await tester.pumpAndSettle();

    expect(
      find.byType(ReauthScreen),
      findsNothing,
      reason: 'sanity: /setup/login is not the re-auth screen',
    );
    // Redirected back to the app rather than showing a login wall.
    expect(
      router.routerDelegate.currentConfiguration.uri.path.startsWith('/setup'),
      isFalse,
      reason: 'A ready device must not sit on a /setup route — which is exactly '
          'why /reauth is not one.',
    );
  });
}
