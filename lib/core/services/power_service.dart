import 'package:flutter/services.dart';

/// Whether the handset is charging, for the media upload preference
/// (M-SYS-031, BUILD_PLAN 11.2b).
///
/// A platform channel rather than `battery_plus`, and the reason is recorded in
/// `MainActivity.kt`: that package pulls three dependencies for one boolean, one
/// of them a **Linux DBus** library under MPL-2.0 — irrelevant to an
/// Android-only app and the only non-permissive licence that would be in the
/// tree.
///
/// **Bounded, because it is a platform channel in the sync path.** Phase 5 lost a
/// whole process to exactly this: `NetworkService.isReachable` awaited
/// `connectivity_plus` with no timeout, a binder never replied, and because runs
/// coalesce on `_inFlight` one hung question disabled sync for the life of the
/// process. The rule that came out of it — *any platform-channel await in the
/// sync path needs a timeout* — is why [timeout] exists.
///
/// **And it fails OPEN.** If the answer cannot be obtained, [isCharging] reports
/// `null` and the preference treats that as "go ahead". A photograph that never
/// leaves the device is worse than a little battery spent, and this is the same
/// judgement Phase 8 made for the role gate: refusing on unknown state is the
/// worse mistake.
class PowerService {
  const PowerService({MethodChannel? channel}) : _channel = channel ?? _default;

  static const _default = MethodChannel('africa.ehealth.smart_commr/power');

  /// Generous — the answer is a synchronous system lookup on the platform side,
  /// so anything approaching this means the binder is not answering at all.
  static const timeout = Duration(seconds: 2);

  final MethodChannel _channel;

  /// `true` charging, `false` not, **`null` if the device would not say**.
  ///
  /// The three-way answer is the point: a caller must be able to tell "not
  /// charging" from "no idea", because they lead to opposite decisions.
  Future<bool?> isCharging() async {
    try {
      return await _channel
          .invokeMethod<bool>('isCharging')
          .timeout(timeout, onTimeout: () => null);
    } on MissingPluginException {
      // A widget test, or a platform without the channel. Not an error.
      return null;
    } on PlatformException {
      return null;
    }
  }
}
