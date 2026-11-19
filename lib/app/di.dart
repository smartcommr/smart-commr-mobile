import 'package:get_it/get_it.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/data/geo_repository.dart';
import '../core/data/project_repository.dart';
import '../core/data/weight_set_repository.dart';
import '../core/db/app_database.dart';
import '../core/diagnostics/diag_log.dart';
import '../core/diagnostics/diagnostics_service.dart';
import '../core/media/activity_photo_queue.dart';
import '../core/media/attendance_sheet_queue.dart';
import '../core/media/attendance_sheet_uploader.dart';
import '../core/media/media_budget.dart';
import '../core/media/media_vault.dart';
import '../core/media/upload_preference.dart';
import '../core/network/api_client.dart';
import '../core/network/cert_pinning.dart';
import '../core/security/app_lock_cubit.dart';
import '../core/security/pin_service.dart';
import '../core/security/secret_store.dart';
import '../core/security/session_vault.dart';
import '../core/security/token_store.dart';
import '../core/services/connectivity_service.dart';
import '../core/services/device_identity_service.dart';
import '../core/services/location_service.dart';
import '../core/services/power_service.dart';
import '../core/services/seed_loader.dart';
import '../core/sync/background_sync.dart';
import '../core/sync/network_service.dart';
import '../core/sync/pull_service.dart';
import '../core/sync/push_service.dart';
import '../core/sync/sent_record_purger.dart';
import '../core/sync/sync_cubit.dart';
import '../core/sync/sync_engine.dart';
import '../core/sync/wipe_service.dart';
import '../env/build_config.dart';
import '../features/auth/data/auth_repository.dart';
import '../features/auth/data/initial_sync_service.dart';
import '../features/auth/data/server_config.dart';
import '../features/auth/data/sign_out_service.dart';
import '../features/auth/presentation/session_cubit.dart';
import '../features/capture/data/draft_progress_service.dart';
import '../features/capture/data/draft_repository.dart';
import '../features/capture/presentation/capture_augmentation.dart';
import '../features/capture/presentation/completed_by_augmentation.dart';
import '../features/capture/presentation/computed_rule.dart';
import '../features/capture/presentation/pre_submit_check.dart';
import '../features/communities/data/community_materializer.dart';
import '../features/communities/data/community_repository.dart';
import '../features/communities/presentation/community_profile_augmentation.dart';
import '../features/communities/presentation/duplicate_guard.dart';
import '../features/monitoring/presentation/monitoring_augmentation.dart';
import '../features/my_work/data/my_work_repository.dart';
import '../features/needs/data/assessment_source.dart';
import '../features/needs/presentation/needs_scoring_rule.dart';
import '../features/needs/presentation/prioritization_augmentation.dart';
import '../features/problems/data/problem_source.dart';
import '../features/problems/presentation/problem_analysis_augmentation.dart';
import '../features/problems/presentation/problem_tree_augmentation.dart';
import '../features/reporting/data/attendance_source.dart';
import '../features/reporting/data/photographed_sheets.dart';
import '../features/reporting/data/tally_source.dart';
import '../features/reporting/presentation/campaign_augmentation.dart';
import '../features/reporting/presentation/campaign_day_summary_rule.dart';
import '../features/reporting/presentation/gesi_total_rule.dart';
import '../features/reporting/presentation/payment_augmentation.dart';
import '../features/reporting/presentation/reporting_augmentation.dart';
import '../features/schedule/data/day_outcome_repository.dart';
import '../features/schedule/data/dip_day_repository.dart';
import '../features/screening/presentation/screening_augmentation.dart';
import '../features/settings/data/org_profile_repository.dart';
import '../features/stakeholders/data/stakeholder_materializer.dart';
import '../features/stakeholders/data/stakeholder_repository.dart';
import '../features/stakeholders/presentation/stakeholder_augmentation.dart';
import '../features/tracker/data/tracker_history_repository.dart';
import '../features/tracker/data/tracker_row_repository.dart';
import '../features/tracker/domain/tracker_kind.dart';
import 'router.dart';

/// Composition root.
///
/// Rule of the architecture (SAD §6.3): blocs depend on domain use-cases,
/// use-cases on repositories, repositories on the database — and only the
/// SyncEngine ever touches the network layer. Feature modules register their
/// own graph in `features/<feature>/<feature>_module.dart` as they are built.
final getIt = GetIt.instance;

Future<void> configureDependencies({
  AppDatabase Function()? database,
  LocationService? locationService,
  SyncEngine? syncEngine,
}) async {
  final prefs = await SharedPreferences.getInstance();
  getIt.registerSingleton<SharedPreferences>(prefs);

  // Opened lazily: first access creates/decrypts the SQLCipher store.
  getIt.registerLazySingleton<AppDatabase>(database ?? AppDatabase.open);

  getIt.registerLazySingleton<DeviceIdentityService>(
      () => DeviceIdentityService(getIt<AppDatabase>()));
  getIt.registerLazySingleton<SeedLoader>(
      () => SeedLoader(getIt<AppDatabase>()));
  getIt.registerLazySingleton<ProjectRepository>(
      () => ProjectRepository(getIt<AppDatabase>(), getIt<DiagLog>()));
  getIt.registerLazySingleton<GeoRepository>(
      () => GeoRepository(getIt<AppDatabase>()));
  // Read by two screens now — My Schedule lists the days, and the capture grid
  // asks whether any exist at all to gate REP-06/07 (M-REP-004) — so it belongs
  // to the composition root rather than being constructed twice.
  getIt.registerLazySingleton<DipDayRepository>(() =>
      DipDayRepository(getIt<AppDatabase>(), getIt<ProjectRepository>()));
  // The schedule's one writer (MOB-13 day outcome, mobile phase 24) — separate
  // from the read-only repository above on purpose.
  getIt.registerLazySingleton<DayOutcomeRepository>(() => DayOutcomeRepository(
        getIt<AppDatabase>(),
        getIt<DeviceIdentityService>(),
        getIt<ProjectRepository>(),
      ));

  // One instance per living tracker (MON-01, MON-03), so a factory param rather than
  // a singleton: every read in the repository filters on its kind, and the kind is
  // therefore constructor state rather than an argument a caller might forget.
  //
  //     getIt<TrackerRowRepository>(param1: TrackerKindConfig.transition)
  getIt.registerFactoryParam<TrackerRowRepository, TrackerKindConfig, void>(
      (config, _) => TrackerRowRepository(
            getIt<AppDatabase>(),
            getIt<DeviceIdentityService>(),
            getIt<ProjectRepository>(),
            config,
          ));

  // Takes the ApiClient — the one read path in this app that goes to the network
  // rather than to drift (see the repository for why history is not mirrored).
  getIt.registerLazySingleton<TrackerHistoryRepository>(
      () => TrackerHistoryRepository(getIt<ApiClient>()));

  getIt.registerLazySingleton<SecretStore>(KeystoreSecretStore.new);
  getIt.registerLazySingleton<PinService>(
      () => PinService(getIt<SecretStore>()));
  getIt.registerLazySingleton<SessionVault>(
      () => SessionVault(getIt<SecretStore>()));
  getIt.registerLazySingleton<TokenStore>(() => TokenStore(
        getIt<SecretStore>(),
        onRotated: () => getIt<SessionVault>().writeBackup(),
      ));
  getIt.registerLazySingleton<ServerConfig>(
      () => ServerConfig(getIt<SharedPreferences>()));
  getIt.registerLazySingleton<ApiClient>(() => ApiClient(
        getIt<TokenStore>(),
        baseUrl: getIt<ServerConfig>().instanceUrl,
        // Off unless this build was given pins (12.5). Scoped to the instance
        // host so a pin cannot break media uploads to object storage, and the
        // refusal is logged as host + port only — a rejected certificate's
        // bytes are not a measurement.
        //
        // The url is passed as a **closure**, unlike `baseUrl` above. This
        // client is built when `SessionCubit` first reaches `AuthRepository`,
        // which is app start — before the setup screen has been answered on a
        // build with no preset `INSTANCE_URL`. Reading it once here would scope
        // the pins to no host for that whole session, which means enforcing them
        // on object storage too. `baseUrl` gets away with it because
        // `onServerChanged` re-points it; nothing re-points the pinning.
        pinning: CertificatePinning.fromConfig(
          BuildConfig.certSha256Pins,
          instanceUrl: () => getIt<ServerConfig>().instanceUrl,
          onRejected: (host, port) => getIt<DiagLog>().error(
            DiagEvent.certPinRejected,
            {'host': host, 'port': port},
          ),
        ),
      ));
  getIt.registerLazySingleton<AppLockCubit>(
    () => AppLockCubit(
      getIt<PinService>(),
      getIt<SecretStore>(),
      idleTimeout: const Duration(seconds: BuildConfig.appLockIdleSeconds),
      backgroundThreshold:
          const Duration(seconds: BuildConfig.appLockBackgroundSeconds),
      // PIN proven → KEK in hand: restore any keystore-lost secrets and
      // refresh the encrypted backup (BUILD_PLAN 2.3). If the DB key had
      // been lost, re-run seeding paths that were skipped at boot.
      onPinVerified: (pin) async {
        final kek = await getIt<PinService>().deriveKek(pin);
        if (kek == null) return;
        final restored = await getIt<SessionVault>().onKekAvailable(kek);
        if (restored.isNotEmpty) {
          await getIt<SeedLoader>().ensureSeeded();
        }
      },
    ),
  );

  getIt.registerLazySingleton<ConnectivityService>(ConnectivityService.new);
  getIt.registerLazySingleton<AuthRepository>(() => AuthRepository(
        getIt<ApiClient>(),
        getIt<TokenStore>(),
        getIt<DeviceIdentityService>(),
        getIt<AppDatabase>(),
      ));
  getIt.registerLazySingleton<OrgProfileRepository>(
      () => OrgProfileRepository(getIt<AppDatabase>(), getIt<MediaVault>()));
  getIt.registerLazySingleton<InitialSyncService>(
      () => InitialSyncService(getIt<PullService>()));
  getIt.registerLazySingleton<CommunityRepository>(
      () => CommunityRepository(getIt<AppDatabase>(), getIt<DiagLog>()));
  getIt.registerLazySingleton<StakeholderRepository>(
      () => StakeholderRepository(getIt<AppDatabase>()));
  getIt.registerLazySingleton<DraftRepository>(() => DraftRepository(
        getIt<AppDatabase>(),
        getIt<DeviceIdentityService>(),
        materializers: [
          CommunityMaterializer(getIt<CommunityRepository>()),
          StakeholderMaterializer(getIt<StakeholderRepository>()),
        ],
        // A discarded Activity Report takes its pictures with it (Phase 27).
        cleanups: [(id) => getIt<ActivityPhotoQueue>().purgeFor(id)],
      ));
  getIt.registerLazySingleton<PreSubmitChecks>(() => PreSubmitChecks([
        DuplicateCommunityCheck(getIt<CommunityRepository>()),
      ]));
  // The render-time seam (see CaptureAugmentation): tool behaviour a
  // published document cannot express.
  // A **factory**, not a singleton: `PrioritizationAugmentation` caches the
  // device's MOB-09 assessments for the capture it belongs to, so each draft
  // has to get its own instance rather than inherit the previous capture's
  // view of the world. The list is rebuilt once per draft open, which is
  // nothing, and no augmentation may hold state that outlives its session.
  getIt.registerFactory<CaptureAugmentations>(() => CaptureAugmentations([
        const StakeholderAugmentation(),
        // REP-07: the plan owns five of the nine identifiers, so they are not
        // rendered as boxes to type into — see CampaignAugmentation.
        CampaignAugmentation(
          getIt<DipDayRepository>(),
          DipGeoNames(getIt<AppDatabase>()),
          // Phase 26: REP-06's revisit rows prefilled from this device's own tally.
          TallySourceRepository(getIt<AppDatabase>()),
        ),
        CompletedByAugmentation(getIt<AuthRepository>()),
        PrioritizationAugmentation(
          AssessmentSourceRepository(getIt<AppDatabase>()),
        ),
        ProblemTreeAugmentation(
          ProblemSourceRepository(getIt<AppDatabase>()),
        ),
        ProblemAnalysisAugmentation(
          ProblemSourceRepository(getIt<AppDatabase>()),
        ),
        const ScreeningAugmentation(),
        // MOB-04's estimated population, grouped with commas as it is typed.
        const CommunityProfileAugmentation(),
        // MON-02's "at least one area assessed" and MON-04's attendee name —
        // both mirroring server validators registered this phase, so the
        // handset refuses before the server has to (M-NFR-007). MON-04 v2 also
        // carries the activity anchor, so it needs the two tracker repositories
        // REP-05 already uses — the same rows, because the server matches an
        // attendance sheet to an activity report on exactly that row id.
        MonitoringAugmentation(
          getIt<TrackerRowRepository>(param1: TrackerKindConfig.implementation),
          getIt<TrackerRowRepository>(param1: TrackerKindConfig.transition),
        ),
        // REP-01/02/05: this week as the default period, the session user's name
        // in the monthly sign-off, and REP-05's plan-row picker over the cached
        // MON-01/MON-03 rows — see ReportingAugmentation.
        ReportingAugmentation(
          getIt<TrackerRowRepository>(param1: TrackerKindConfig.implementation),
          getIt<TrackerRowRepository>(param1: TrackerKindConfig.transition),
          getIt<AuthRepository>(),
          // REP-05's "Activity pictures" section (Phase 27).
          getIt<ActivityPhotoQueue>(),
        ),
        // REP-03: the same plan-row picker, plus the prefill from the attendance
        // this device captured for the activity — the server validates the payment
        // sheet against that attendance, so copying the names is what makes the
        // check pass (W-REP-013).
        PaymentAugmentation(
          getIt<TrackerRowRepository>(param1: TrackerKindConfig.implementation),
          getIt<TrackerRowRepository>(param1: TrackerKindConfig.transition),
          AttendanceSourceRepository(getIt<AppDatabase>()),
          PhotographedSheets(getIt<AppDatabase>()),
        ),
      ]));
  // The `computed` seam (see ComputedRule): shared rules a document names by
  // id, rather than behaviour attached to a tool. Registered against the
  // contract, so any document naming `needs_scoring_v1` gets Section H.
  getIt.registerLazySingleton<ComputedRules>(() => const ComputedRules([
        NeedsScoringRule(),
        GesiTotalRule(),
        // REP-07 v2's end-of-day summary tile (rule rep07_day_summary_v1).
        CampaignDaySummaryRule(),
      ]));
  getIt.registerLazySingleton<WeightSetRepository>(
      () => WeightSetRepository(getIt<AppDatabase>()));
  // Overridable: a widget test has no GPS radio, and a form that waits
  // forever for a fix cannot be driven.
  getIt.registerLazySingleton<LocationService>(
      () => locationService ?? const GeolocatorLocationService());
  getIt.registerLazySingleton<DraftProgressService>(() => DraftProgressService(
        getIt<AppDatabase>(),
        computedRules: getIt<ComputedRules>().all,
      ));
  getIt.registerLazySingleton<SignOutService>(() => SignOutService(
        getIt<ApiClient>(),
        getIt<TokenStore>(),
        getIt<PinService>(),
        getIt<AppDatabase>(),
      ));
  getIt.registerLazySingleton<SessionCubit>(() => SessionCubit(
        getIt<AuthRepository>(),
        getIt<ServerConfig>(),
        getIt<PinService>(),
        onServerChanged: (url) => getIt<ApiClient>().setBaseUrl(url),
      ));
  getIt.registerLazySingleton<GoRouter>(
      () => createRouter(getIt<SessionCubit>()));

  // ------------------------------------------------------------------ sync --
  // The only part of the app allowed to speak HTTP (SAD §6.3). Everything
  // above reads and writes the local database and lets this reconcile.
  getIt.registerLazySingleton<DiagLog>(() => DiagLog(getIt<AppDatabase>()));
  getIt.registerLazySingleton<NetworkService>(() => NetworkService(
        getIt<ConnectivityService>(),
        getIt<ApiClient>(),
      ));
  getIt.registerLazySingleton<PushService>(() => PushService(
        getIt<ApiClient>(),
        getIt<AppDatabase>(),
        getIt<DeviceIdentityService>(),
        getIt<DiagLog>(),
      ));
  getIt.registerLazySingleton<PullService>(() => PullService(
        getIt<ApiClient>(),
        getIt<AppDatabase>(),
        getIt<CommunityRepository>(),
        getIt<DiagLog>(),
        // 11.5: the org profile is a plain authenticated GET mirrored locally,
        // and its logo is cached into the vault while the presigned url is still
        // alive (D17/D14).
        orgProfile: getIt<OrgProfileRepository>(),
        vault: getIt<MediaVault>(),
      ));
  // MON-04's paper path (Phase 9), registered as **two** services on purpose.
  // The vault holds the bytes encrypted; the uploader walks the four calls
  // contract §7.7 defines and records each step's id, because none of them is
  // idempotent by content.
  //
  // The split is what keeps "no capture flow gained a network call" true by
  // construction: the capture screen resolves the queue, which has no
  // `ApiClient` to give it, and only the sync engine resolves the uploader. One
  // service owning both halves was correct in behaviour and unprovable by
  // inspection — see the note on AttendanceSheetQueue.
  getIt.registerLazySingleton<MediaVault>(() => MediaVault());
  getIt.registerLazySingleton<SentRecordPurger>(() => SentRecordPurger(
      getIt<AppDatabase>(), getIt<SharedPreferences>(), getIt<DiagLog>()));
  // The budget sits on the capture side too, and has no `ApiClient` either: it
  // reads the vault directory and the media table, and that is all it needs to
  // refuse a photograph or free space (M-DATA-005).
  getIt.registerLazySingleton<MediaBudget>(() => MediaBudget(
        getIt<AppDatabase>(),
        getIt<MediaVault>(),
        getIt<DiagLog>(),
      ));
  // The Wi-Fi / charging preference. Capture-side too: it only ever answers a
  // question, and the sync engine is the only thing that asks (11.2b).
  getIt.registerLazySingleton<PowerService>(() => const PowerService());
  getIt.registerLazySingleton<UploadPreference>(() => UploadPreference(
        getIt<SharedPreferences>(),
        getIt<ConnectivityService>(),
        getIt<PowerService>(),
      ));
  // Phase 27: an Activity Report's pictures. The capture half only — the
  // uploader hands them in from a sync run, after the report itself.
  getIt.registerLazySingleton<ActivityPhotoQueue>(
      () => ActivityPhotoQueue(
            getIt<AppDatabase>(),
            getIt<MediaVault>(),
            getIt<DiagLog>(),
            getIt<MediaBudget>(),
          ));
  getIt.registerLazySingleton<AttendanceSheetQueue>(
      () => AttendanceSheetQueue(
            getIt<AppDatabase>(),
            getIt<MediaVault>(),
            getIt<DiagLog>(),
            getIt<MediaBudget>(),
          ));
  getIt.registerLazySingleton<AttendanceSheetUploader>(
      () => AttendanceSheetUploader(
            getIt<AppDatabase>(),
            getIt<ApiClient>(),
            getIt<MediaVault>(),
            getIt<DiagLog>(),
          ));
  getIt.registerLazySingleton<WipeService>(() => WipeService(
        prefs: getIt<SharedPreferences>(),
        db: getIt<AppDatabase>(),
        tokens: getIt<TokenStore>(),
        vault: getIt<SessionVault>(),
        pins: getIt<PinService>(),
        diag: getIt<DiagLog>(),
      ));
  getIt.registerLazySingleton<SyncScheduler>(SyncScheduler.new);
  // Overridable: a widget test has no connectivity plugin and no server, and
  // a banner whose spinner is driven by a run that can never finish makes
  // `pumpAndSettle` hang forever. Same seam as [locationService].
  getIt.registerLazySingleton<SyncEngine>(
    () =>
        syncEngine ??
        DefaultSyncEngine(
          sheets: getIt<AttendanceSheetUploader>(),
          budget: getIt<MediaBudget>(),
          sentRecords: getIt<SentRecordPurger>(),
          uploads: getIt<UploadPreference>(),
          push: getIt<PushService>(),
          pull: getIt<PullService>(),
          network: getIt<NetworkService>(),
          db: getIt<AppDatabase>(),
          diag: getIt<DiagLog>(),
          wipe: getIt<WipeService>(),
          registerBackgroundTask: () => getIt<SyncScheduler>().register(),
          // The engine must not know about navigation, and the session cubit
          // must not know about sync; this callback is the seam between them.
          onWiped: () => getIt<SessionCubit>().markWiped(),
        ),
  );
  getIt.registerLazySingleton<SyncCubit>(() => SyncCubit(
        getIt<SyncEngine>(),
        getIt<AppDatabase>(),
        getIt<PushService>(),
        getIt<MyWorkRepository>(),
      ));
  getIt.registerLazySingleton<MyWorkRepository>(
      () => MyWorkRepository(getIt<AppDatabase>()));
  getIt.registerLazySingleton<DiagnosticsService>(() => DiagnosticsService(
        getIt<ApiClient>(),
        getIt<AppDatabase>(),
        getIt<DeviceIdentityService>(),
        getIt<DiagLog>(),
      ));
}
