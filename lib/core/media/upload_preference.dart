import 'package:shared_preferences/shared_preferences.dart';

import '../services/connectivity_service.dart';
import '../services/power_service.dart';

/// When photographs may leave the handset (M-SYS-031, BUILD_PLAN 11.2b).
///
/// **This gates media and nothing else.** A form is worth more than a photograph
/// of one, so the batch push never consults this class — the sync engine asks it
/// only around the media drain, which already runs after the push for the same
/// reason (Phase 5's head-of-line lesson). A worker who has chosen "Wi-Fi only"
/// has said something about their data plan, not about whether their work should
/// reach the office.
///
/// **Both preferences default to OFF, and that is a deliberate choice against the
/// obvious one.** "Wi-Fi only" looks like the considerate default until you
/// picture a worker whose settlement has no Wi-Fi at all: every sheet they
/// photograph then sits on the phone indefinitely, and the reviewer waiting for it
/// has no way to know why. A photographed attendance sheet is ~200 KB — a few naira
/// of data — so the cost of sending it is small and the cost of never sending it is
/// somebody's payment record. The preference exists for the supervisor or worker
/// who wants the control, not as an opinion imposed on everybody.
///
/// **Every unknown fails OPEN.** If the platform will not say whether it is
/// charging, or the connection type is not one this build recognises, the upload
/// proceeds. Same judgement as Phase 8's role gate: refusing on unknown state is
/// the worse mistake, and here it would strand evidence.
class UploadPreference {
  UploadPreference(this._prefs, this._connectivity, this._power);

  static const wifiOnlyKey = 'media_upload_wifi_only';
  static const chargingOnlyKey = 'media_upload_charging_only';

  final SharedPreferences _prefs;
  final ConnectivityService _connectivity;
  final PowerService _power;

  bool get wifiOnly => _prefs.getBool(wifiOnlyKey) ?? false;
  bool get chargingOnly => _prefs.getBool(chargingOnlyKey) ?? false;

  Future<void> setWifiOnly(bool value) => _prefs.setBool(wifiOnlyKey, value);
  Future<void> setChargingOnly(bool value) =>
      _prefs.setBool(chargingOnlyKey, value);

  /// Whether media may upload right now, and why not when it may not.
  ///
  /// Returns a reason rather than a bare bool so the screen can tell a worker
  /// *"waiting for Wi-Fi"* instead of leaving a sheet sitting at "Waiting to
  /// send" with no explanation — which is indistinguishable from a broken
  /// uploader, and this project has spent days on that confusion before.
  Future<UploadGate> evaluate() async {
    if (wifiOnly) {
      final unmetered = await _connectivity.isUnmetered();
      // `null` is "cannot tell" and passes. Only a definite `false` holds.
      if (unmetered == false) return UploadGate.waitingForWifi;
    }
    if (chargingOnly) {
      final charging = await _power.isCharging();
      if (charging == false) return UploadGate.waitingForCharger;
    }
    return UploadGate.allowed;
  }
}

/// Why media is or is not moving. Ordered by what a worker would ask.
enum UploadGate {
  allowed,
  waitingForWifi,
  waitingForCharger;

  bool get isAllowed => this == UploadGate.allowed;
}
