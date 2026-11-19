import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../db/db_key_manager.dart';
import 'secret_store.dart';
import 'token_store.dart';

/// Resilient backup for the two secrets the app cannot afford to lose
/// (BUILD_PLAN 2.3): the refresh token and the SQLCipher database key.
///
/// Primary custody is the platform keystore ([SecretStore]). Some OEMs drop
/// keystore entries under aggressive storage management — so whenever the
/// PIN is in hand (setup or unlock), the secrets are also written to an
/// **AES-256-GCM encrypted file** keyed by the PIN-derived KEK
/// ([PinService.deriveKek]). A keystore-encrypted backup could not survive
/// keystore loss; a PIN-derived one does.
///
/// Accepted trade-off (documented in BUILD_PLAN): losing both the keystore
/// AND the PIN loses local data — synced data lives on the server.
class SessionVault {
  SessionVault(this._secrets, {Future<Directory> Function()? directory})
      : _directory = directory ?? getApplicationSupportDirectory;

  final SecretStore _secrets;
  final Future<Directory> Function() _directory;

  static const backupFileName = 'vault_backup_v1.bin';

  /// Keystore keys under vault custody.
  static const guardedKeys = [
    TokenStore.refreshKey,
    DbKeyManager.keyName,
  ];

  final _cipher = AesGcm.with256bits();
  List<int>? _kek;

  bool get hasKek => _kek != null;

  Future<File> _backupFile() async =>
      File(p.join((await _directory()).path, backupFileName));

  /// Called with the KEK derived from the verified PIN (setup/unlock).
  /// Restores any keystore-lost secrets from the backup, then refreshes the
  /// backup with current values. Returns the keys that had to be restored.
  Future<List<String>> onKekAvailable(List<int> kek) async {
    _kek = kek;
    final restored = await restoreMissingSecrets();
    await writeBackup();
    return restored;
  }

  /// Rewrites the backup from current keystore values. No-op without a KEK
  /// (the next unlock writes it).
  Future<void> writeBackup() async {
    final kek = _kek;
    if (kek == null) return;

    final secrets = <String, String>{};
    for (final key in guardedKeys) {
      final value = await _secrets.read(key);
      if (value != null) secrets[key] = value;
    }
    if (secrets.isEmpty) return;

    final box = await _cipher.encrypt(
      utf8.encode(jsonEncode(secrets)),
      secretKey: SecretKey(kek),
    );
    final file = await _backupFile();
    // Write-then-rename: a kill mid-write never corrupts the good backup.
    final tmp = File('${file.path}.tmp');
    await tmp.writeAsString(jsonEncode({
      'n': base64Encode(box.nonce),
      'c': base64Encode(box.cipherText),
      'm': base64Encode(box.mac.bytes),
    }));
    await tmp.rename(file.path);
  }

  /// Restores keystore-missing secrets from the backup. Returns the keys
  /// restored (empty when nothing was missing, no backup, or MAC failure —
  /// a wrong KEK can never corrupt the keystore).
  Future<List<String>> restoreMissingSecrets() async {
    final kek = _kek;
    if (kek == null) return const [];

    final missing = <String>[];
    for (final key in guardedKeys) {
      final value = await _secrets.read(key);
      if (value == null || value.isEmpty) missing.add(key);
    }
    if (missing.isEmpty) return const [];

    final file = await _backupFile();
    if (!await file.exists()) return const [];

    final Map<String, dynamic> raw;
    final List<int> clear;
    try {
      raw = jsonDecode(await file.readAsString()) as Map<String, dynamic>;
      clear = await _cipher.decrypt(
        SecretBox(
          base64Decode(raw['c'] as String),
          nonce: base64Decode(raw['n'] as String),
          mac: Mac(base64Decode(raw['m'] as String)),
        ),
        secretKey: SecretKey(kek),
      );
    } catch (_) {
      return const []; // corrupt file or wrong KEK — keystore untouched
    }

    final secrets =
        (jsonDecode(utf8.decode(clear)) as Map<String, dynamic>)
            .cast<String, String>();
    final restored = <String>[];
    for (final key in missing) {
      final value = secrets[key];
      if (value != null) {
        await _secrets.write(key, value);
        restored.add(key);
      }
    }
    return restored;
  }

  Future<bool> backupExists() async => (await _backupFile()).exists();

  /// Remote wipe / logout-everywhere: the backup dies with the keystore.
  Future<void> destroy() async {
    _kek = null;
    final file = await _backupFile();
    if (await file.exists()) await file.delete();
  }
}
