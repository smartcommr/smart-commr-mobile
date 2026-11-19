import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:smart_commr/core/db/app_database.dart';
import 'package:smart_commr/core/security/app_lock_cubit.dart';
import 'package:smart_commr/core/security/pin_service.dart';
import 'package:smart_commr/core/security/secret_store.dart';
import 'package:smart_commr/core/security/token_store.dart';
import 'package:smart_commr/features/auth/data/server_config.dart';
import 'package:smart_commr/features/auth/presentation/session_cubit.dart';

import '../helpers/fakes.dart';

/// AC-M-SYS-004-A (BUILD_PLAN Phase 2 DoD, logic layer):
/// airplane mode + expired/absent token + correct PIN → Home with full
/// capture capability. The routing stage must be `ready` — never a login
/// wall — and the local PIN must unlock, with zero network involvement.
void main() {
  test(
      'established device: no token + offline + correct PIN → ready, '
      'unlocked, capture-capable', () async {
    SharedPreferences.setMockInitialValues(
        {'instance_url': 'https://org.example'});
    final prefs = await SharedPreferences.getInstance();
    final db = AppDatabase.forTesting();
    addTearDown(db.close);

    final store = InMemorySecretStore();
    final pins = PinService(store, iterations: 10);
    final tokens = TokenStore(store);

    // Established device: initial sync completed on some earlier day…
    await db.kvPut('initial_sync_complete', '1');
    // …the worker set a PIN…
    await pins.setPin('4321');
    // …and the session token has expired server-side / been cleared.
    await tokens.clear();

    // No ApiClient, no connectivity, no network anywhere in this test:
    // that IS the airplane mode assertion — the stage derivation and the
    // unlock below simply never touch them.
    final session = SessionCubit(
      FakeAuthFacts(db, hasSessionValue: false),
      ServerConfig(prefs),
      pins,
    );
    await session.recompute();
    expect(session.state.stage, SessionStage.ready,
        reason: 'an expired token must never wall an established device');

    final lock = AppLockCubit(pins, store);
    addTearDown(lock.close);
    await lock.init();
    expect(lock.state.locked, isTrue);
    expect(await lock.unlockWithPin('4321'), isTrue);
    expect(lock.state.locked, isFalse);

    // Capture-capable: the capture write path (encrypted DB) is open.
    await db.kvPut('smoke_capture_write', 'ok');
    expect(await db.kvGet('smoke_capture_write'), 'ok');
  });
}
