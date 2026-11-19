import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:shared_preferences/shared_preferences.dart';

import 'app/app.dart';
import 'app/di.dart';
import 'core/db/db_key_manager.dart';
import 'core/security/session_vault.dart';
import 'core/services/seed_loader.dart';
import 'core/sync/sync_engine.dart';
import 'core/sync/wipe_service.dart';

/// Make the bundled fonts' licences visible from Settings → About →
/// "View licences" (`showLicensePage`).
///
/// Both families are SIL OFL 1.1, which is permissive and imposes nothing on
/// this app's own source — but it does require the copyright notice and licence
/// to travel with the font. SMART CoMM-R ships as source for organizations to
/// build themselves, so "travel with" means: in the repo for whoever builds it,
/// and in the APK for whoever runs it. This covers the second half.
void _registerFontLicences() {
  LicenseRegistry.addLicense(() async* {
    for (final (family, path) in const [
      ('Inter', 'assets/licences/Inter-OFL.txt'),
      ('JetBrains Mono', 'assets/licences/JetBrainsMono-OFL.txt'),
    ]) {
      yield LicenseEntryWithLineBreaks(
          [family], await rootBundle.loadString(path));
    }
  });
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  _registerFontLicences();

  // FIRST, before anything can open the database: finish a remote wipe that
  // was interrupted (M-SYS-003). Destroying the key and deleting the file is
  // only a safe pair of steps while nothing holds a connection — see
  // WipeService for why the destructive half deliberately lives at boot.
  await WipeService.finishPendingAtBoot(await SharedPreferences.getInstance());

  await configureDependencies();

  // Keystore-loss guard (BUILD_PLAN 2.3): if the DB key is gone but a
  // PIN-KEK backup exists, do NOT touch the database yet — getOrCreateKey
  // would mint a fresh key and the existing encrypted file would become
  // unreadable. The unlock screen restores the key (AppLockCubit
  // onPinVerified → SessionVault), which then re-runs seeding.
  final dbKeyIntact = await const DbKeyManager().hasKey();
  final canOpenDb = dbKeyIntact || !await getIt<SessionVault>().backupExists();

  if (canOpenDb) {
    // First launch: option lists must exist before any capture screen opens
    // (M-SYS-011); no-op on every launch after that.
    await getIt<SeedLoader>().ensureSeeded();

    // Opportunistic background sync (M-SYS-022). Registered once per launch
    // and deliberately after seeding: a task that fires mid-seed would find
    // half a device. Failure to register is not fatal — the foreground
    // triggers are the ones that matter (BUILD_PLAN 5.4).
    await getIt<SyncEngine>().scheduleBackground();
  }

  runApp(const SmartCommrApp());
}
