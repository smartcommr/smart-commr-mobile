import 'package:integration_test/integration_test_driver.dart';

/// Host-side driver for `flutter drive` runs (tool/durability/run.sh).
/// Unlike `flutter test`, driving leaves the app installed between runs,
/// which is what lets a durability scenario span a force-kill and a reboot.
Future<void> main() => integrationDriver();
