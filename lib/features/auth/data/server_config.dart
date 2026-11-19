import 'package:shared_preferences/shared_preferences.dart';

import '../../../env/build_config.dart';

/// Which Platform instance this device talks to (M-SYS-001).
///
/// Resolution order: compile-time preset (`--dart-define=INSTANCE_URL`,
/// the standard org build) wins; otherwise the URL captured at first run.
/// Locked fleets (`ALLOW_SERVER_OVERRIDE=false`) never show setup UI.
/// The URL is configuration, not a secret — SharedPreferences is fine, and
/// it deliberately survives remote wipe (same org, fresh enrolment).
class ServerConfig {
  ServerConfig(this._prefs);

  final SharedPreferences _prefs;

  static const _key = 'instance_url';

  String? get instanceUrl => BuildConfig.hasPresetInstance
      ? BuildConfig.instanceUrl
      : _prefs.getString(_key);

  bool get isConfigured => (instanceUrl ?? '').isNotEmpty;

  bool get canEdit =>
      BuildConfig.allowServerOverride && !BuildConfig.hasPresetInstance;

  Future<void> setInstanceUrl(String url) => _prefs.setString(_key, url);

  /// Hostname label rules (RFC-lite): Uri.tryParse is too lenient — it
  /// percent-encodes garbage like spaces into a "valid" host.
  static final _host = RegExp(
      r'^[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?'
      r'(\.[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?)*$');

  /// Validates + canonicalizes user input; null when unusable.
  /// Bare domains get https:// ; trailing slashes drop; only http(s) pass
  /// (http kept for local development against docker-dev).
  static String? normalize(String input) {
    var raw = input.trim();
    if (raw.isEmpty) return null;
    if (!raw.contains('://')) raw = 'https://$raw';
    final uri = Uri.tryParse(raw);
    if (uri == null ||
        !(uri.scheme == 'https' || uri.scheme == 'http') ||
        !_host.hasMatch(uri.host) ||
        // A real instance is a domain, an IP, or localhost — never a
        // single bare word.
        !(uri.host.contains('.') || uri.host == 'localhost')) {
      return null;
    }
    // Rebuild from parts: uri.replace(query: '') would keep a dangling '?'
    // that later swallows request paths into the query string.
    final defaultPort = uri.isScheme('https') ? 443 : 80;
    final port =
        uri.hasPort && uri.port != defaultPort ? ':${uri.port}' : '';
    return '${uri.scheme}://${uri.host}$port';
  }
}
