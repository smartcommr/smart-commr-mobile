/// Per-organization build configuration (open-source distribution model).
///
/// SMART CoMM-R is self-hosted: every deploying organization builds this app
/// pointed at its own Platform instance (SAD P-ADR-002). All variability is
/// compile-time `--dart-define` configuration — never code edits:
///
///   flutter build apk \
///     --dart-define=INSTANCE_URL=https://commr.myorg.ng \
///     --dart-define=ALLOW_SERVER_OVERRIDE=false
///
/// With no INSTANCE_URL, first run shows the server-setup screen
/// (QR / manual entry — M-SYS-001). With a preset, setup is skipped;
/// ALLOW_SERVER_OVERRIDE=false locks the URL for managed fleets.
abstract final class BuildConfig {
  /// Preset Platform instance URL for this distribution ('' = ask on first run).
  static const instanceUrl = String.fromEnvironment('INSTANCE_URL');

  /// Whether the user may change the server URL at first run.
  static const allowServerOverride =
      bool.fromEnvironment('ALLOW_SERVER_OVERRIDE', defaultValue: true);

  static bool get hasPresetInstance => instanceUrl.isNotEmpty;

  /// Inactivity auto-lock threshold (AC-M-SYS-004-A). Override in dev/test
  /// builds: --dart-define=APP_LOCK_IDLE_SECONDS=10
  static const appLockIdleSeconds =
      int.fromEnvironment('APP_LOCK_IDLE_SECONDS', defaultValue: 300);

  /// Lock when the app spends longer than this in the background.
  static const appLockBackgroundSeconds =
      int.fromEnvironment('APP_LOCK_BACKGROUND_SECONDS', defaultValue: 60);

  /// Holds the launch screen open for this many milliseconds, once, at startup.
  ///
  /// **Zero by default, and it should stay zero.** A worker opening this app in a
  /// compound is not waiting to admire a logo, and a minimum splash duration is a
  /// second of their day taken to make the software look considered. The app is
  /// ready when it is ready.
  ///
  /// It exists because the launch is otherwise hard to *look at*: the screen is
  /// sub-second on a warm device, and Flutter builds no semantics tree that early,
  /// so a `uiautomator` dump of the first frame is six nodes with no labels.
  /// Reviewing the brand, or filming it for anyone, needs a way to hold it still.
  /// (Screenshots and screen recording used to be ruled out by FLAG_SECURE too;
  /// that was removed 2026-08-13, so they now work — but a frame that is gone in
  /// 300 ms is still not one you can catch.)
  ///
  ///     flutter run --dart-define=SPLASH_HOLD_MS=5000
  ///
  /// Same family as [appLockIdleSeconds], which the durability harness stretches
  /// so a scripted run does not hit a PIN pad mid-scenario.
  static const splashHoldMs =
      int.fromEnvironment('SPLASH_HOLD_MS', defaultValue: 0);

  /// Comma-separated SHA-256 hex digests of leaf certificates this build will
  /// accept for its instance ('' = platform trust store only, the default).
  ///
  /// Per-instance like [instanceUrl], because a self-hosted app has no
  /// certificate its authors could pin for it. See `core/network/cert_pinning.dart`
  /// for how to compute one and for why leaf pinning is opt-in — it must be
  /// rotated before the certificate is, and more than one pin is allowed
  /// precisely so a fleet can ride through a renewal.
  static const certSha256Pins = String.fromEnvironment('CERT_SHA256_PINS');

  /// The version the About screen shows, and the one a supervisor reads out when
  /// something is wrong (11.6).
  ///
  /// **Duplicated from `pubspec.yaml` on purpose, and pinned by a test.** Flutter
  /// exposes no way to read the pubspec version at runtime without
  /// `package_info_plus`, and this build declined a three-package dependency for
  /// one boolean in 11.2b — it is not going to take one for a string. The obvious
  /// hazard is that the two drift, so
  /// `test/core/build_config_test.dart` fails the build when they do. A constant
  /// with a test behind it beats a dependency, and beats a comment asking people
  /// to remember.
  /// The build number is derived from the version (1.0.2 → 102) rather than
  /// counted. Android requires `versionCode` to rise with every release and
  /// never reuses one; deriving it means two releases can never collide, and a
  /// number read off a handset says which version it belongs to.
  static const appVersion = '1.3.10+125';
}
