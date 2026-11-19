import 'dart:convert';

import '../../../core/db/app_database.dart';
import '../../../core/network/api_client.dart';
import '../../../core/security/token_store.dart';
import '../../../core/services/device_identity_service.dart';

/// Login, device binding, and session facts (FR-M-001/002).
///
/// Login is the only online-required moment in the app's life. The session
/// user + permissions land in the encrypted KV store so role gating
/// (supervisor tiles) works offline forever after.
class AuthRepository {
  AuthRepository(this._api, this._tokens, this._device, this._db);

  final ApiClient _api;
  final TokenStore _tokens;
  final DeviceIdentityService _device;
  final AppDatabase _db;

  static const sessionUserKey = 'session_user';
  static const permissionsKey = 'session_permissions';
  static const initialSyncDoneKey = 'initial_sync_complete';

  /// POST /auth/token with the device binding (contract §1). Throws
  /// [ApiException] on failure.
  Future<void> login({
    required String email,
    required String password,
  }) async {
    final deviceId = await _device.deviceId();
    final (envelope, refreshCookie) = await _api.postUnauthenticated(
      '/api/v1/auth/token',
      {'email': email, 'password': password, 'device_id': deviceId},
    );
    final data = envelope.data as Map<String, dynamic>;

    _tokens.setAccess(data['access'] as String);
    if (refreshCookie != null) await _tokens.setRefreshToken(refreshCookie);

    await _db.kvPut(sessionUserKey, jsonEncode(data['user']));
    await _db.kvPut(permissionsKey, jsonEncode(data['permissions'] ?? []));
  }

  Future<bool> hasSession() => _tokens.hasSession();

  Future<Map<String, dynamic>?> sessionUser() async {
    final raw = await _db.kvGet(sessionUserKey);
    return raw == null ? null : jsonDecode(raw) as Map<String, dynamic>;
  }

  /// The signed-in user's id, or null when no session is cached.
  Future<String?> sessionUserId() => idOf(_db);

  /// The same answer from a bare database handle.
  ///
  /// Static because the readers that filter on *is this mine* — My Schedule,
  /// the DIP day picker — hold a database and have no business holding an
  /// [ApiClient] or a [TokenStore] to ask who is signed in. One definition of
  /// the session user, so two surfaces cannot disagree about who that is.
  ///
  /// Null on a missing or unreadable row rather than throwing: this is read on
  /// the path that decides what a worker's schedule contains, and a schedule
  /// that blew up on a corrupt KV entry would read as the plan having vanished.
  static Future<String?> idOf(AppDatabase db) async {
    final raw = await db.kvGet(sessionUserKey);
    if (raw == null) return null;
    try {
      final decoded = jsonDecode(raw);
      return decoded is Map<String, dynamic>
          ? (decoded['id'] as Object?)?.toString()
          : null;
    } on FormatException {
      return null;
    }
  }

  /// The permission codes this session holds, as the Platform granted them at
  /// login (`identity.services.get_effective_permissions`).
  ///
  /// Read from the encrypted KV store, so role gating works offline for the
  /// life of the install — the same reason login writes it there. An empty set
  /// means "we do not know", which callers must treat as *not* a denial: a
  /// handset provisioned before this was read must not silently lose tools.
  Future<Set<String>> permissions() async {
    final raw = await _db.kvGet(permissionsKey);
    if (raw == null) return const {};
    try {
      final decoded = jsonDecode(raw);
      return decoded is List ? decoded.whereType<String>().toSet() : const {};
    } on FormatException {
      return const {};
    }
  }

  Future<bool> isInitialSyncDone() async =>
      await _db.kvGet(initialSyncDoneKey) == '1';

  Future<void> markInitialSyncDone() => _db.kvPut(initialSyncDoneKey, '1');
}
