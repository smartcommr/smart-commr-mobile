import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:smart_commr/app/di.dart';
import 'package:smart_commr/core/data/project_repository.dart';
import 'package:smart_commr/core/db/app_database.dart';
import 'package:smart_commr/core/services/location_service.dart';
import 'package:smart_commr/core/sync/sync_engine.dart';
import 'package:smart_commr/features/auth/data/auth_repository.dart';

import 'fake_location.dart';

/// Boots DI as an already-provisioned device (server configured, initial
/// sync done) so widget tests skip the first-run flow. Provisioning-flow tests
/// set up their own state instead.
///
/// Note the app lands on **Home**, not the capture grid — see [landOnCapture].
Future<void> configureReadyDevice({
  LocationService? locationService,
  SyncEngine? syncEngine,

  /// Language the app comes up in — `LocaleCubit` reads it once, at
  /// construction, so it has to be in prefs before DI is configured.
  String? locale,

  /// Select a project as part of booting.
  ///
  /// Off by default only because most suites seed their own project and rely on
  /// the app auto-selecting it when it is the only one — adding a second here
  /// would silently disable that. A test that drives a project-scoped capture
  /// wants this, or [activateTestProject]; see the note there.
  bool withProject = false,
}) async {
  SharedPreferences.setMockInitialValues({
    'instance_url': 'https://test.local',
    if (locale != null) 'app_locale': locale,
  });
  await configureDependencies(
    database: AppDatabase.forTesting,
    // No GPS radio in a widget test: geo_point shows its "no fix" state
    // rather than spinning, which is also what a denied device does.
    locationService: locationService ?? const NoLocationService(),
    // No connectivity plugin and no server either. The real engine would emit
    // "running", spin the banner's progress indicator, and `pumpAndSettle`
    // would never settle — so widget tests get an engine that does nothing
    // unless a test deliberately supplies one that does.
    syncEngine: syncEngine ?? NoopSyncEngine(),
  );
  await getIt<AppDatabase>().kvPut(AuthRepository.initialSyncDoneKey, '1');
  if (withProject) await activateTestProject();
}

/// The id every test project uses, so a test that needs to assert on the
/// stamped project has one name for it.
const testProjectId = 'test-project';

/// Selects a project, because a provisioned device has one.
///
/// Reach for this in any suite that captures through the real composition root.
/// Booting with no project is not a neutral starting point — it is a state
/// provisioning does not produce (choosing a project is a step of it; a run that
/// skips it files every capture with `project: null`). That gap mattered: a
/// MOB-04 capture made with no project was dropped on its way to the communities
/// mirror, so the device showed no mapped community anywhere, and no widget test
/// could see it because every one of them was in the state that triggers it.
Future<void> activateTestProject({
  String id = testProjectId,
  String name = 'Test Project',
}) async {
  final db = getIt<AppDatabase>();
  await db.into(db.refProjects).insertOnConflictUpdate(
        RefProjectsCompanion.insert(id: id, name: name),
      );
  await getIt<ProjectRepository>().setActive((id: id, name: name));
}


/// Walk a booted app to the capture grid.
///
/// The app's landing screen moved from the grid to Home with the navigation
/// change, so a suite that drives a capture tool has to get there first. This
/// lives in one place rather than in the twenty-odd suites that need it, so the
/// next navigation change is one edit and not twenty.
Future<void> landOnCapture(WidgetTester tester) async {
  getIt<GoRouter>().go('/capture');
  await tester.pumpAndSettle();
}
