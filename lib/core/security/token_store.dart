import 'secret_store.dart';

/// Session token custody (M-SYS-001/006).
///
/// The access token is memory-only — it lives 15 minutes server-side and is
/// re-minted via refresh, so persisting it buys nothing. The refresh token
/// (the backend's rotating `commr_refresh` cookie value, 7-day life) is the
/// durable credential: keystore primary, with a PIN-KEK-encrypted file
/// backup maintained by SessionVault for OEMs that lose keystore entries.
///
/// An expired/absent token never blocks the app: daily unlock is the local
/// PIN (AC-M-SYS-004-A) — tokens only matter to the sync engine.
class TokenStore {
  TokenStore(this._secrets, {this.onRotated});

  final SecretStore _secrets;

  /// Fires after the refresh token rotates — DI wires this to
  /// SessionVault.writeBackup so the encrypted backup never holds a
  /// server-side-invalidated token.
  final Future<void> Function()? onRotated;

  static const refreshKey = 'refresh_token_v1';

  String? _access;

  String? get access => _access;

  // ignore: use_setters_to_change_properties
  void setAccess(String? token) => _access = token;

  Future<String?> refreshToken() => _secrets.read(refreshKey);

  Future<void> setRefreshToken(String token) async {
    await _secrets.write(refreshKey, token);
    await onRotated?.call();
  }

  Future<void> clear() async {
    _access = null;
    await _secrets.delete(refreshKey);
  }

  Future<bool> hasSession() async =>
      (await refreshToken())?.isNotEmpty ?? false;
}
