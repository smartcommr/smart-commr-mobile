import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:smart_commr/app/app_lock_gate.dart';
import 'package:smart_commr/core/l10n/hausa_fallback_delegates.dart';
import 'package:smart_commr/core/security/app_lock_cubit.dart';
import 'package:smart_commr/core/security/pin_service.dart';
import 'package:smart_commr/core/security/secret_store.dart';
import 'package:smart_commr/core/sync/sync_engine.dart';
import 'package:smart_commr/core/widgets/pin_pad.dart';
import 'package:smart_commr/l10n/gen/app_localizations.dart';

Widget _host(AppLockCubit cubit, Widget child) {
  return BlocProvider.value(
    value: cubit,
    child: MaterialApp(
      localizationsDelegates: const [
        AppLocalizations.delegate,
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
        HausaMaterialLocalizationsDelegate(),
        HausaCupertinoLocalizationsDelegate(),
      ],
      supportedLocales: AppLocalizations.supportedLocales,
      home: child,
    ),
  );
}

Future<void> _enterPin(WidgetTester tester, String pin) async {
  for (final digit in pin.split('')) {
    await tester.tap(find.widgetWithText(InkWell, digit));
    await tester.pump();
  }
  await tester.pumpAndSettle();
}

void main() {
  late InMemorySecretStore store;
  late PinService pins;
  late AppLockCubit cubit;

  setUp(() {
    store = InMemorySecretStore();
    pins = PinService(store, iterations: 10);
    cubit = AppLockCubit(pins, store);
    // AppLockGate drives the sync engine's foreground triggers, including the
    // one for the launch itself, so mounting it needs an engine registered.
    // These tests are about the lock, so it is one that does nothing.
    GetIt.instance.registerSingleton<SyncEngine>(NoopSyncEngine());
  });

  tearDown(() async {
    await cubit.close();
    await GetIt.instance.reset();
  });

  testWidgets('locked app shows LockScreen; correct PIN reveals content',
      (tester) async {
    await pins.setPin('4321');
    await cubit.init();

    await tester.pumpWidget(
        _host(cubit, const AppLockGate(child: Text('CAPTURE GRID'))));
    await tester.pumpAndSettle();

    expect(find.text('CAPTURE GRID'), findsNothing);
    expect(find.text('Enter your PIN'), findsOneWidget);

    await _enterPin(tester, '0000');
    expect(find.text('Wrong PIN. Try again.'), findsOneWidget);
    expect(find.text('CAPTURE GRID'), findsNothing);

    await _enterPin(tester, '4321');
    expect(find.text('CAPTURE GRID'), findsOneWidget);

    // Cancel the idle timer the unlock armed, or the binding's
    // pending-timer invariant fails at test teardown.
    cubit.lock();
    await tester.pumpAndSettle();
  });

  testWidgets(
      'lock screen survives overlay-dependent interactions (tooltip) — '
      'the gate sits above the Navigator so it must provide its own Overlay',
      (tester) async {
    await pins.setPin('4321');
    await cubit.init();

    await tester.pumpWidget(
        _host(cubit, const AppLockGate(child: Text('CAPTURE GRID'))));
    await tester.pumpAndSettle();

    // Long-press backspace: Tooltip inserts an OverlayEntry. Without an
    // Overlay above LockScreen this throws "No Overlay widget found".
    await tester.longPress(find.byIcon(Icons.backspace_outlined));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('Enter your PIN'), findsOneWidget);
  });

  testWidgets('disarmed app never shows the lock screen', (tester) async {
    await cubit.init();
    await tester.pumpWidget(
        _host(cubit, const AppLockGate(child: Text('CAPTURE GRID'))));
    await tester.pumpAndSettle();
    expect(find.text('CAPTURE GRID'), findsOneWidget);
  });

  testWidgets('PinPad reports completion and supports backspace',
      (tester) async {
    String? completed;
    await tester.pumpWidget(_host(
        cubit,
        Scaffold(
            body: PinPad(onCompleted: (pin) => completed = pin))));

    await tester.tap(find.widgetWithText(InkWell, '1'));
    await tester.pump();
    await tester.tap(find.widgetWithText(InkWell, '9'));
    await tester.pump();
    await tester.tap(find.byIcon(Icons.backspace_outlined));
    await tester.pump();
    for (final d in ['2', '3', '4']) {
      await tester.tap(find.widgetWithText(InkWell, d));
      await tester.pump();
    }
    expect(completed, '1234');
  });
}
