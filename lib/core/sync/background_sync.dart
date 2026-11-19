import 'dart:ui' show DartPluginRegistrant;

import 'package:shared_preferences/shared_preferences.dart';
import 'package:workmanager/workmanager.dart';

import '../../features/auth/data/server_config.dart';
import '../../features/communities/data/community_repository.dart';
import '../db/app_database.dart';
import '../diagnostics/diag_log.dart';
import '../network/api_client.dart';
import '../security/secret_store.dart';
import '../security/token_store.dart';
import '../services/connectivity_service.dart';
import '../services/device_identity_service.dart';
import 'network_service.dart';
import 'pull_service.dart';
import 'push_service.dart';
import 'sent_record_purger.dart';
import 'wipe_service.dart';

/// Opportunistic background sync (BUILD_PLAN 5.4, M-SYS-022, M-NFR-004).
///
/// ## Why this is explicitly a bonus
///
/// The handsets this app ships to are Tecno, Infinix and Itel — OEMs whose
/// power managers kill background work aggressively and silently, and whose
/// users are unlikely to find the settings screen that would stop them. A
/// design that needed this task to run would be a design that loses data on
/// the actual field hardware. So nothing here is load-bearing: every one of
/// these runs is a run the foreground triggers would have done anyway, just
/// earlier. If Android never schedules it, the app is correct and the worker
/// notices nothing.
///
/// ## The isolate rules
///
/// `executeTask` runs in a **fresh isolate** with no access to the UI
/// isolate's singletons. Two consequences that are easy to get wrong:
///
///  * The drift connection cannot be shared. This builds its own
///    [AppDatabase], which means a second SQLCipher connection to the same
///    file — safe for the short read/write bursts a sync run makes, and the
///    reason the whole task is wrapped so a lock contention returns quietly
///    instead of crashing.
///  * Plugins are not registered automatically for a background isolate;
///    `DartPluginRegistrant.ensureInitialized()` has to run before anything
///    touches the keystore or SharedPreferences.
///
/// The task always reports success. Telling WorkManager a run failed earns an
/// OS-scheduled retry, which duplicates the backoff the outbox already owns
/// and does it without the outbox's knowledge.
const syncTaskName = 'commr.sync.periodic';
const syncTaskUniqueName = 'commr.sync.periodic.unique';

@pragma('vm:entry-point')
void syncCallbackDispatcher() {
  Workmanager().executeTask((task, inputData) async {
    if (task != syncTaskName) return true;
    try {
      await _runBackgroundSync();
    } on Object {
      // Never surface a failure: see the class docs on retries.
    }
    return true;
  });
}

Future<void> _runBackgroundSync() async {
  DartPluginRegistrant.ensureInitialized();

  final prefs = await SharedPreferences.getInstance();

  // A device mid-wipe must not sync. Finish the wipe instead — this is a
  // pre-database moment, exactly where the destructive half belongs.
  if (await WipeService.finishPendingAtBoot(prefs)) return;

  final serverConfig = ServerConfig(prefs);
  final instanceUrl = serverConfig.instanceUrl;
  if (instanceUrl == null) return; // never provisioned

  final db = AppDatabase.open();
  try {
    final diag = DiagLog(db);
    final tokens = TokenStore(const KeystoreSecretStore());
    if (!await tokens.hasSession()) return;

    final api = ApiClient(tokens, baseUrl: instanceUrl);
    final network = NetworkService(ConnectivityService(), api);
    final device = DeviceIdentityService(db);
    final push = PushService(api, db, device, diag);

    // The push service is built before the reachability question so the answer
    // can be told whether anything is waiting: a handset whose connectivity
    // plugin misreports must still get its probe when there are captures to
    // send. Built, not drained — nothing has left the device yet.
    if (!await network.isReachable(hasWork: await push.pendingCount() > 0)) {
      return;
    }

    final pull = PullService(api, db, CommunityRepository(db), diag);

    final report = await push.drain();
    // Inbox only, deliberately, and that includes not refreshing the assigned
    // project set here. A device that only ever gets background runs therefore
    // applies inbox rows against whatever assignments the last foreground sync
    // left behind.
    //
    // Written down rather than left to be discovered, because it *is* a
    // decision: adding `pullReference()` would keep the set current for a cheap
    // request on a healthy device, but on one that has been offline for weeks
    // it means pulling the whole geo snapshot inside a WorkManager window.
    // The staleness fails open — rows are kept slightly too long, never hidden
    // wrongly — and scoping is applied at read time in the foreground anyway,
    // so nothing here can show a worker another team's data.
    final pulled = await pull.pullInbox();
    // The same daily, best-effort clear the foreground run does (Phase 28).
    await SentRecordPurger(db, prefs, diag).autoClear();
    await diag.info(DiagEvent.backgroundTaskRan, {
      'pushed': report.sent,
      'outcomes': pulled.outcomes,
    });

    // A wipe instruction seen here is recorded durably by the pull; the
    // destructive half runs at the next boot, where it is safe.
  } finally {
    await db.close();
  }
}

/// Registers/cancels the periodic task. Kept separate from the engine so the
/// engine stays testable without a platform channel.
class SyncScheduler {
  const SyncScheduler();

  /// Hourly, not the 15-minute WorkManager floor. The foreground triggers
  /// already cover the moments that matter (open the app, submit a capture,
  /// walk back into signal), so extra ticks buy little and the M-NFR-004
  /// budget is 2% of battery per day for *all* background work.
  static const period = Duration(hours: 1);

  Future<void> register() async {
    await Workmanager().initialize(syncCallbackDispatcher);
    await Workmanager().registerPeriodicTask(
      syncTaskUniqueName,
      syncTaskName,
      frequency: period,
      // Keep, not replace: a re-registration on every launch must not reset
      // the interval and postpone the run that was about to happen.
      existingWorkPolicy: ExistingPeriodicWorkPolicy.keep,
      constraints: Constraints(
        networkType: NetworkType.connected,
        // Never compete with the torch and the camera for the last 15%.
        requiresBatteryNotLow: true,
      ),
      backoffPolicy: BackoffPolicy.exponential,
      backoffPolicyDelay: const Duration(minutes: 10),
    );
  }

  Future<void> cancel() => Workmanager().cancelByUniqueName(syncTaskUniqueName);
}
