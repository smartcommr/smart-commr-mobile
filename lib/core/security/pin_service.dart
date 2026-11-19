import 'dart:convert';
import 'dart:isolate';
import 'dart:math';

import 'package:crypto/crypto.dart';

import 'secret_store.dart';

/// App-lock PIN (M-SYS-002/004) — fully local, works offline forever.
///
/// The PIN itself is never stored. A PBKDF2-HMAC-SHA256 verifier (unique
/// random salt, [iterations] rounds) lives in the platform keystore via
/// [SecretStore]; verification is a constant-time comparison.
///
/// [deriveKek] derives a *different* key from the same PIN (separate salt
/// context) — Phase 2's resilient token/DB-key backup wraps its secrets with
/// this KEK, which is what lets the backup survive OEM keystore loss
/// (BUILD_PLAN 2.3 design decision).
class PinService {
  PinService(this._store, {this.iterations = 30000});

  final SecretStore _store;
  final int iterations;

  static const _recordKey = 'app_lock_pin_v1';
  static const pinLength = 4;

  Future<bool> isSet() async => await _store.read(_recordKey) != null;

  Future<void> setPin(String pin) async {
    final salt = _randomBytes(16);
    final verifier =
        await _derive(pin, [...salt, ...utf8.encode('verify')], iterations);
    await _store.write(
      _recordKey,
      jsonEncode({
        'salt': base64Encode(salt),
        'verifier': base64Encode(verifier),
        'iterations': iterations,
      }),
    );
  }

  Future<bool> verify(String pin) async {
    final raw = await _store.read(_recordKey);
    if (raw == null) return false;
    final record = jsonDecode(raw) as Map<String, dynamic>;
    final salt = base64Decode(record['salt'] as String);
    final expected = base64Decode(record['verifier'] as String);
    final actual = await _derive(
      pin,
      [...salt, ...utf8.encode('verify')],
      record['iterations'] as int,
    );
    return _constantTimeEquals(expected, actual);
  }

  /// Key-encryption key for the resilient secret backup (used from Phase 2).
  /// Requires the PIN to be set; uses the same stored salt with a distinct
  /// context so the KEK can never be confused with the verifier.
  Future<List<int>?> deriveKek(String pin) async {
    final raw = await _store.read(_recordKey);
    if (raw == null) return null;
    final record = jsonDecode(raw) as Map<String, dynamic>;
    final salt = base64Decode(record['salt'] as String);
    return _derive(
      pin,
      [...salt, ...utf8.encode('kek')],
      record['iterations'] as int,
    );
  }

  /// Removing the PIN disarms the app lock (and, from Phase 2, invalidates
  /// the KEK-wrapped backup).
  Future<void> clear() => _store.delete(_recordKey);

  /// Rounds above which the derivation is moved **off the calling isolate**.
  ///
  /// [_pbkdf2] is a tight synchronous HMAC-SHA256 loop — deliberately
  /// expensive, because that cost is the whole defence for a four-digit PIN.
  /// At production strength it was being paid on the isolate that draws, on
  /// the most frequent interaction this app has (the daily unlock,
  /// M-SYS-002/004): whatever it costs, the worker watches the screen not
  /// respond for exactly that long. ~90 ms on a development Mac, and this ships
  /// to Tecno/Infinix/Itel handsets an order of magnitude slower, debug slower
  /// again.
  ///
  /// The threshold is not a micro-optimisation. An isolate hop costs more than
  /// a few hundred rounds would, and — the reason it is load-bearing — awaiting
  /// a *real* isolate inside `testWidgets` deadlocks against its fake clock,
  /// which is how this was found: moving every derivation off-isolate hung
  /// `lock_flow_test` indefinitely. Tests that use a handful of rounds stay
  /// synchronous and honest; production work goes off the UI thread.
  static const isolateThresholdRounds = 1000;

  /// `Isolate.run` rather than `compute` so this stays usable from plain Dart
  /// tests with no Flutter binding.
  static Future<List<int>> _derive(String pin, List<int> salt, int rounds) async =>
      rounds >= isolateThresholdRounds
          ? Isolate.run(() => _pbkdf2(pin, salt, rounds: rounds))
          : _pbkdf2(pin, salt, rounds: rounds);

  static List<int> _pbkdf2(String pin, List<int> salt, {int? rounds}) {
    final hmac = Hmac(sha256, utf8.encode(pin));
    // PBKDF2 block 1: U1 = HMAC(pin, salt || INT(1)); Ui = HMAC(pin, Ui-1).
    var u = hmac.convert([...salt, 0, 0, 0, 1]).bytes;
    final output = List<int>.of(u);
    for (var i = 1; i < (rounds ?? 30000); i++) {
      u = hmac.convert(u).bytes;
      for (var j = 0; j < output.length; j++) {
        output[j] ^= u[j];
      }
    }
    return output;
  }

  static bool _constantTimeEquals(List<int> a, List<int> b) {
    if (a.length != b.length) return false;
    var diff = 0;
    for (var i = 0; i < a.length; i++) {
      diff |= a[i] ^ b[i];
    }
    return diff == 0;
  }

  static List<int> _randomBytes(int n) {
    final random = Random.secure();
    return List<int>.generate(n, (_) => random.nextInt(256));
  }
}
