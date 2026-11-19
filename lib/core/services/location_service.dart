import 'dart:async';

import 'package:geolocator/geolocator.dart';

/// One position fix, in the shape the rendering contract's `geo_point`
/// widget stores (§4): `{lat, lng, accuracy_m, captured_at}`.
class GeoFix {
  const GeoFix({
    required this.latitude,
    required this.longitude,
    required this.accuracyM,
    required this.capturedAt,
  });

  final double latitude;
  final double longitude;
  final double accuracyM;
  final DateTime capturedAt;

  bool meets(int thresholdM) => accuracyM <= thresholdM;

  /// [degraded] marks a fix accepted below the required accuracy — the
  /// record is still worth having, and the reviewer can see why (SAD §9.5).
  Map<String, dynamic> toPayload({required bool degraded}) => {
    'lat': latitude,
    'lng': longitude,
    'accuracy_m': accuracyM,
    'captured_at': capturedAt.toUtc().toIso8601String(),
    if (degraded) 'degraded': true,
  };

  static GeoFix? fromPayload(Object? value) {
    if (value is! Map) return null;
    final lat = (value['lat'] as num?)?.toDouble();
    final lng = (value['lng'] as num?)?.toDouble();
    if (lat == null || lng == null) return null;
    return GeoFix(
      latitude: lat,
      longitude: lng,
      accuracyM: (value['accuracy_m'] as num?)?.toDouble() ?? double.infinity,
      capturedAt:
          DateTime.tryParse(value['captured_at'] as String? ?? '') ??
              DateTime.fromMillisecondsSinceEpoch(0),
    );
  }

  static bool isDegraded(Object? value) =>
      value is Map && value['degraded'] == true;
}

/// Why a fix is unavailable. Each maps to a plain-language explanation and,
/// where the worker can act, a way out (FRD §6.3).
enum GeoAvailability { ready, serviceDisabled, denied, deniedForever }

/// Position fixes for `geo_point` capture (M-SYS-030).
///
/// An interface so capture screens can be driven in tests without a GPS
/// radio, and so the real implementation stays the only thing that touches
/// the geolocator plugin.
abstract interface class LocationService {
  /// Checks the location service and asks for permission if it can.
  Future<GeoAvailability> ensureAvailable();

  /// Fixes as they arrive, most recent last. Accuracy usually improves for
  /// the first several seconds, which is why capture watches rather than
  /// taking a single reading.
  Stream<GeoFix> watch();

  /// Opens the OS settings page a permanently-denied permission needs.
  Future<void> openPermissionSettings();
}

class GeolocatorLocationService implements LocationService {
  const GeolocatorLocationService();

  @override
  Future<GeoAvailability> ensureAvailable() async {
    if (!await Geolocator.isLocationServiceEnabled()) {
      return GeoAvailability.serviceDisabled;
    }
    var permission = await Geolocator.checkPermission();
    if (permission == LocationPermission.denied) {
      permission = await Geolocator.requestPermission();
    }
    return switch (permission) {
      LocationPermission.always ||
      LocationPermission.whileInUse => GeoAvailability.ready,
      LocationPermission.deniedForever => GeoAvailability.deniedForever,
      _ => GeoAvailability.denied,
    };
  }

  @override
  Stream<GeoFix> watch() => Geolocator.getPositionStream(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.best,
          // Every fix matters while the worker waits for accuracy to settle,
          // so no distance filter.
          distanceFilter: 0,
        ),
      ).map(
        (p) => GeoFix(
          latitude: p.latitude,
          longitude: p.longitude,
          accuracyM: p.accuracy,
          capturedAt: p.timestamp,
        ),
      );

  @override
  Future<void> openPermissionSettings() => Geolocator.openAppSettings();
}
