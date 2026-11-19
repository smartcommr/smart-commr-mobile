import 'dart:math';

import '../security/secret_store.dart';

/// Manages the SQLCipher database key (M-NFR-005, M-SYS-003).
///
/// A random 256-bit key is generated on first launch and held in the
/// platform keystore via [SecretStore]. The store is unreadable
/// without this key, which is exactly the property remote wipe relies on:
/// destroy the key + delete the file and the data is gone.
///
/// The key is additionally under SessionVault custody: a PIN-KEK-encrypted
/// file backup restores it when an OEM drops keystore entries under
/// aggressive memory management (BUILD_PLAN 2.3).
class DbKeyManager {
  /// Goes through the app's own [SecretStore] abstraction rather than
  /// flutter_secure_storage directly, so the wipe sequence — the one code path
  /// whose whole job is destroying this key — can be tested without a
  /// platform keystore.
  const DbKeyManager([this._storage = const KeystoreSecretStore()]);

  /// Public so SessionVault can guard the same entry.
  static const keyName = 'sqlcipher_db_key_v1';
  final SecretStore _storage;

  Future<String> getOrCreateKey() async {
    final existing = await _storage.read(keyName);
    if (existing != null && existing.isNotEmpty) return existing;

    final key = _generateHexKey();
    await _storage.write(keyName, key);
    return key;
  }

  Future<bool> hasKey() async {
    final existing = await _storage.read(keyName);
    return existing != null && existing.isNotEmpty;
  }

  /// Remote wipe support: with the key gone, the database file is noise.
  Future<void> destroyKey() => _storage.delete(keyName);

  static String _generateHexKey() {
    final random = Random.secure();
    final bytes = List<int>.generate(32, (_) => random.nextInt(256));
    return bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  }
}
