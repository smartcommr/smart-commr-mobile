import 'package:flutter_test/flutter_test.dart';
import 'package:smart_commr/core/security/app_lock_cubit.dart';
import 'package:smart_commr/core/security/pin_service.dart';
import 'package:smart_commr/core/security/secret_store.dart';

void main() {
  late InMemorySecretStore store;
  late PinService pins;

  setUp(() {
    store = InMemorySecretStore();
    // Low iteration count: tests exercise logic, not brute-force cost.
    pins = PinService(store, iterations: 10);
  });

  group('PinService', () {
    test('set → verify roundtrip; wrong PIN rejected', () async {
      expect(await pins.isSet(), isFalse);
      await pins.setPin('4321');
      expect(await pins.isSet(), isTrue);
      expect(await pins.verify('4321'), isTrue);
      expect(await pins.verify('1234'), isFalse);
    });

    test('the raw PIN never appears in storage', () async {
      await pins.setPin('4321');
      final stored = await store.read('app_lock_pin_v1');
      expect(stored, isNot(contains('4321')));
    });

    test('KEK differs from the verifier and is deterministic', () async {
      await pins.setPin('4321');
      final kek1 = await pins.deriveKek('4321');
      final kek2 = await pins.deriveKek('4321');
      expect(kek1, kek2);
      expect(kek1, hasLength(32));
      expect(await pins.verify(String.fromCharCodes(kek1!)), isFalse);
    });

    test('clear disarms', () async {
      await pins.setPin('4321');
      await pins.clear();
      expect(await pins.isSet(), isFalse);
      expect(await pins.verify('4321'), isFalse);
    });
  });

  group('AppLockCubit', () {
    AppLockCubit cubit({Duration idle = const Duration(minutes: 5)}) =>
        AppLockCubit(pins, store,
            idleTimeout: idle,
            backgroundThreshold: const Duration(milliseconds: 80));

    test('no PIN → disarmed and unlocked', () async {
      final c = cubit();
      await c.init();
      expect(c.state.enabled, isFalse);
      expect(c.state.locked, isFalse);
      await c.close();
    });

    test('armed installs start locked; PIN unlocks; wrong PIN flags',
        () async {
      await pins.setPin('4321');
      final c = cubit();
      await c.init();
      expect(c.state.locked, isTrue);

      expect(await c.unlockWithPin('0000'), isFalse);
      expect(c.state.failedAttempt, isTrue);
      expect(c.state.locked, isTrue);

      expect(await c.unlockWithPin('4321'), isTrue);
      expect(c.state.locked, isFalse);
      expect(c.state.failedAttempt, isFalse);
      await c.close();
    });

    test('idle timeout locks', () async {
      await pins.setPin('4321');
      final c = cubit(idle: const Duration(milliseconds: 50));
      await c.init();
      await c.unlockWithPin('4321');
      expect(c.state.locked, isFalse);

      await Future<void>.delayed(const Duration(milliseconds: 120));
      expect(c.state.locked, isTrue);
      await c.close();
    });

    test('touch keeps an active user unlocked past the idle timeout',
        () async {
      await pins.setPin('4321');
      final c = cubit(idle: const Duration(milliseconds: 100));
      await c.init();
      await c.unlockWithPin('4321');

      for (var i = 0; i < 4; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 60));
        c.touch();
      }
      expect(c.state.locked, isFalse);
      await c.close();
    });

    test('long background stay locks; short one does not', () async {
      await pins.setPin('4321');
      final c = cubit();
      await c.init();
      await c.unlockWithPin('4321');

      c.appBackgrounded();
      c.appResumed(); // immediate return — under threshold
      expect(c.state.locked, isFalse);

      c.appBackgrounded();
      await Future<void>.delayed(const Duration(milliseconds: 120));
      c.appResumed();
      expect(c.state.locked, isTrue);
      await c.close();
    });

    test('biometric enrollment persists and biometric unlock works',
        () async {
      await pins.setPin('4321');
      final c = cubit();
      await c.init();
      await c.setBiometricEnabled(true);
      c.unlockedByBiometric();
      expect(c.state.locked, isFalse);
      await c.close();

      final reopened = cubit();
      await reopened.init();
      expect(reopened.state.biometricEnabled, isTrue);
      expect(reopened.state.locked, isTrue);
      await reopened.close();
    });
  });

  group('PinService at production strength', () {
    test('set / verify / deriveKek round-trip across the isolate boundary',
        () async {
      // The default 30 000 rounds is above `isolateThresholdRounds`, so this is
      // the only test that exercises the off-isolate path the real app takes —
      // every other PIN test runs a handful of rounds and stays inline. Worth
      // one slow test: the isolate hop has to send the pin, salt and rounds and
      // get bytes back, and a mistake there would only ever show up on a
      // handset, at unlock, which is the worst place to find it.
      final pins = PinService(InMemorySecretStore());
      await pins.setPin('4321');

      expect(await pins.verify('4321'), isTrue);
      expect(await pins.verify('1234'), isFalse);

      // The KEK is a *different* key from the same PIN, and stable.
      final kek = await pins.deriveKek('4321');
      expect(kek, isNotNull);
      expect(kek, isNot(equals(await pins.deriveKek('9999'))));
      expect(kek, equals(await pins.deriveKek('4321')));
    });
  });
}
