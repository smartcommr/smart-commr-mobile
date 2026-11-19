import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_commr/core/network/api_error_l10n.dart';
import 'package:smart_commr/core/network/api_exception.dart';
import 'package:smart_commr/features/auth/presentation/login_screen.dart';
import 'package:smart_commr/features/auth/presentation/session_cubit.dart';
import 'package:smart_commr/l10n/gen/app_localizations.dart';

import '../helpers/fakes.dart';

/// How a failed sign-in is told to the worker.
///
/// Reported from a handset on 2026-08-12: sign-in against a live instance was
/// failing and **the message could not be read**. The error sat in a hand-typed
/// `SizedBox(height: 32)` just above the button — one line's worth — so anything
/// longer was cut off with nothing to indicate it. A worker cannot act on a
/// sentence they can only see the top of, and sign-in is the one screen where
/// being stuck means the app is unusable.
class _StubSessionCubit extends Cubit<SessionState> implements SessionCubit {
  _StubSessionCubit() : super(const SessionState(stage: SessionStage.needsLogin));

  void fail(ApiErrorKind kind) =>
      emit(state.copyWith(busy: false, error: kind));

  void rebuildWithSameError() => emit(state.copyWith(busy: false));

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late _StubSessionCubit session;

  setUp(() => session = _StubSessionCubit());
  tearDown(() => session.close());

  Future<void> pump(WidgetTester tester, {Size? surface}) async {
    if (surface != null) {
      tester.view.physicalSize = surface;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
    }
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: BlocProvider<SessionCubit>.value(
          value: session,
          child: LoginScreen(connectivity: FakeConnectivity(online: true)),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('a long failure message is shown in full, not clipped',
      (tester) async {
    // A narrow surface forces the sentence onto more than one line — which is
    // exactly what the 32-pixel box could not accommodate. Under the old code
    // this overflowed; the assertion is that it lays out cleanly AND that the
    // text really did need the extra room, so the test cannot pass by rendering
    // one truncated line.
    await pump(tester, surface: const Size(320, 900));
    session.fail(ApiErrorKind.timeout);
    await tester.pumpAndSettle();

    final l10n = await AppLocalizations.delegate.load(const Locale('en'));
    final message = const ApiException(ApiErrorKind.timeout).text(l10n);

    expect(tester.takeException(), isNull, reason: 'nothing overflowed');

    final inline = find.descendant(
      of: find.byType(Form),
      matching: find.text(message),
    );
    expect(inline, findsOneWidget);

    final rendered = tester.renderObject<RenderBox>(inline);
    expect(rendered.size.height, greaterThan(32),
        reason: 'the message needs more than the one line it used to get, so '
            'this is the case the old fixed height cut off');
  });

  testWidgets('the failure also arrives as a message that fades', (tester) async {
    await pump(tester);
    expect(find.byType(SnackBar), findsNothing);

    session.fail(ApiErrorKind.timeout);
    await tester.pumpAndSettle();

    final l10n = await AppLocalizations.delegate.load(const Locale('en'));
    final message = const ApiException(ApiErrorKind.timeout).text(l10n);
    expect(
      find.descendant(
          of: find.byType(SnackBar), matching: find.text(message)),
      findsOneWidget,
    );

    // It goes away on its own, and the screen's own copy stays behind — a
    // worker who looks up late must still be able to read what went wrong.
    await tester.pump(const Duration(seconds: 10));
    await tester.pumpAndSettle();
    expect(find.byType(SnackBar), findsNothing);
    expect(
      find.descendant(of: find.byType(Form), matching: find.text(message)),
      findsOneWidget,
    );
  });

  testWidgets('it does not re-appear while the same error sits on the state',
      (tester) async {
    // Every keystroke correcting a password rebuilds this screen. Without
    // `listenWhen` the snack bar would be raised again on each one, so a message
    // meant to fade would follow the worker down the form and cover the button.
    await pump(tester);
    session.fail(ApiErrorKind.timeout);
    await tester.pumpAndSettle();
    expect(find.byType(SnackBar), findsOneWidget);

    await tester.pump(const Duration(seconds: 10));
    await tester.pumpAndSettle();
    expect(find.byType(SnackBar), findsNothing);

    session.rebuildWithSameError();
    await tester.pumpAndSettle();
    expect(find.byType(SnackBar), findsNothing);
  });
}
