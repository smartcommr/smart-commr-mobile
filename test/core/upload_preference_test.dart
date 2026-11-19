import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:smart_commr/core/media/upload_preference.dart';
import 'package:smart_commr/core/services/connectivity_service.dart';
import 'package:smart_commr/core/services/power_service.dart';

/// The media upload preference (M-SYS-031, BUILD_PLAN 11.2b).
///
/// Two switches, and the interesting behaviour is entirely in what happens when
/// the device will not answer a question.
class _Connectivity implements ConnectivityService {
  _Connectivity(this._unmetered);
  final bool? _unmetered;

  @override
  Future<bool> isOnline() async => true;

  @override
  Stream<bool> get onlineChanges => const Stream.empty();

  @override
  Future<bool?> isUnmetered() async => _unmetered;
}

/// A power source scripted to answer `true`, `false`, or `null` ("cannot tell").
///
/// Hanging is deliberately **not** faked here — the real [PowerService] is
/// exercised against a mock channel further down, because the timeout is the
/// thing worth testing and a fake that returns a pending future would only test
/// the fake.
class _Power extends PowerService {
  const _Power(this._answer)
      : super(channel: const MethodChannel('test/power'));

  final bool? _answer;

  @override
  Future<bool?> isCharging() async => _answer;
}

void main() {
  // Required for `TestDefaultBinaryMessengerBinding` below — the platform-channel
  // group mocks a real channel, which needs the binding up.
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => SharedPreferences.setMockInitialValues({}));

  Future<UploadPreference> prefFor({
    bool? unmetered,
    bool? charging,
    bool wifiOnly = false,
    bool chargingOnly = false,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    final p = UploadPreference(
      prefs,
      _Connectivity(unmetered),
      _Power(charging),
    );
    await p.setWifiOnly(wifiOnly);
    await p.setChargingOnly(chargingOnly);
    return p;
  }

  group('defaults', () {
    test('both switches are OFF on a phone that has never been told', () async {
      // Reads a preference that has had **nothing written to it** — the point
      // mutation testing caught: `prefFor` sets both switches explicitly, so it
      // could never have failed if the default flipped to `true`. A
      // Wi-Fi-only-by-default build strands every sheet on a handset that never
      // sees Wi-Fi, and nothing on the device would explain why.
      final prefs = await SharedPreferences.getInstance();
      final fresh = UploadPreference(
          prefs, _Connectivity(false), const _Power(false));
      expect(prefs.getBool(UploadPreference.wifiOnlyKey), isNull);
      expect(prefs.getBool(UploadPreference.chargingOnlyKey), isNull);
      expect(fresh.wifiOnly, isFalse);
      expect(fresh.chargingOnly, isFalse);
      expect(await fresh.evaluate(), UploadGate.allowed);
    });

    test('both switches are OFF, so media uploads on any connection', () async {
      final p = await prefFor(unmetered: false, charging: false);
      expect(p.wifiOnly, isFalse);
      expect(p.chargingOnly, isFalse);
      // Metered and unplugged, and still allowed — because the alternative
      // default strands a sheet on a phone that never sees Wi-Fi, and a
      // photograph that never arrives costs more than a few naira of data.
      expect(await p.evaluate(), UploadGate.allowed);
    });
  });

  group('wifi only', () {
    test('holds on mobile data and passes on Wi-Fi', () async {
      expect(
        await (await prefFor(unmetered: false, wifiOnly: true)).evaluate(),
        UploadGate.waitingForWifi,
      );
      expect(
        await (await prefFor(unmetered: true, wifiOnly: true)).evaluate(),
        UploadGate.allowed,
      );
    });

    test('an unrecognised connection FAILS OPEN', () async {
      // `null` is "cannot tell" — a VPN, or a `ConnectivityResult` value a future
      // connectivity_plus adds. Holding on that would silently strand every
      // photograph on the fleet, and it would look like a broken uploader rather
      // than a mis-read enum.
      expect(
        await (await prefFor(unmetered: null, wifiOnly: true)).evaluate(),
        UploadGate.allowed,
      );
    });
  });

  group('charging only', () {
    test('holds when unplugged and passes when charging', () async {
      expect(
        await (await prefFor(charging: false, chargingOnly: true)).evaluate(),
        UploadGate.waitingForCharger,
      );
      expect(
        await (await prefFor(charging: true, chargingOnly: true)).evaluate(),
        UploadGate.allowed,
      );
    });

    test('a platform that will not say FAILS OPEN', () async {
      expect(
        await (await prefFor(charging: null, chargingOnly: true)).evaluate(),
        UploadGate.allowed,
      );
    });
  });

  group('both on', () {
    test('Wi-Fi is reported first, because it is the one a worker can act on',
        () async {
      final p = await prefFor(
          unmetered: false, charging: false, wifiOnly: true, chargingOnly: true);
      expect(await p.evaluate(), UploadGate.waitingForWifi);
    });

    test('passes only when both are satisfied', () async {
      expect(
        await (await prefFor(
                unmetered: true,
                charging: false,
                wifiOnly: true,
                chargingOnly: true))
            .evaluate(),
        UploadGate.waitingForCharger,
      );
      expect(
        await (await prefFor(
                unmetered: true,
                charging: true,
                wifiOnly: true,
                chargingOnly: true))
            .evaluate(),
        UploadGate.allowed,
      );
    });
  });

  group('the real PowerService', () {
    test('a missing platform channel is not an error — it reports null', () async {
      // Exactly the widget-test and desktop case. `MissingPluginException` must
      // read as "cannot tell", so the preference fails open rather than throwing
      // inside a sync run.
      expect(await const PowerService().isCharging(), isNull);
    });

    test('a channel that throws reports null rather than propagating', () async {
      const channel = MethodChannel('africa.ehealth.smart_commr/power');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
        throw PlatformException(code: 'UNAVAILABLE');
      });
      addTearDown(() => TestDefaultBinaryMessengerBinding
          .instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null));

      expect(await const PowerService().isCharging(), isNull);
    });

    test('a channel that never answers times out instead of hanging the run',
        () async {
      // The Phase 5 failure in miniature: a platform channel with no timeout in
      // the sync path took out sync for a whole process, because runs coalesce
      // on `_inFlight` and one unanswered question blocks them all.
      const channel = MethodChannel('africa.ehealth.smart_commr/power');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) => Completer<Object?>().future);
      addTearDown(() => TestDefaultBinaryMessengerBinding
          .instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null));

      expect(
        await const PowerService().isCharging().timeout(
              PowerService.timeout + const Duration(seconds: 2),
            ),
        isNull,
      );
    });
  });
}
