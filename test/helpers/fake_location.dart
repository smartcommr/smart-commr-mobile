import 'package:smart_commr/core/services/location_service.dart';

/// A device with no position fixes — the default for tests that are not
/// about geo capture. `geo_point` never blocks, so a form still submits.
class NoLocationService implements LocationService {
  const NoLocationService();

  @override
  Future<GeoAvailability> ensureAvailable() async => GeoAvailability.denied;

  @override
  Stream<GeoFix> watch() => const Stream.empty();

  @override
  Future<void> openPermissionSettings() async {}
}

/// Emits the fixes a test scripts, in order — accuracy usually improving,
/// the way a real radio behaves.
class ScriptedLocationService implements LocationService {
  ScriptedLocationService(this.fixes, {this.availability = GeoAvailability.ready});

  final List<GeoFix> fixes;
  final GeoAvailability availability;
  var settingsOpened = false;

  @override
  Future<GeoAvailability> ensureAvailable() async => availability;

  @override
  Stream<GeoFix> watch() => Stream.fromIterable(fixes);

  @override
  Future<void> openPermissionSettings() async => settingsOpened = true;
}
