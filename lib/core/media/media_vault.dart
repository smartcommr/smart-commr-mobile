import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as digest;
import 'package:cryptography/cryptography.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../security/secret_store.dart';

/// Encrypted, content-addressed storage for media the device holds
/// (M-SYS-031, M-NFR-005).
///
/// The store is app-private *and* encrypted, for the same reason the database is
/// both: app-private is an OS promise that a rooted handset does not keep, and a
/// photographed attendance sheet is a page of people's names and phone numbers.
/// AES-GCM with a 256-bit key in the platform keystore, so a remote wipe that
/// destroys the key leaves the files as noise — the same property
/// [DbKeyManager] relies on.
///
/// **Addressed by the sha256 of the plaintext**, not of the ciphertext. Two
/// reasons: photographing one sheet twice is then one row and one upload, and the
/// digest is the one the server's `sha256` field means (a ciphertext digest would
/// be a number only this install could reproduce). GCM's nonce is random per
/// write, so identical plaintext still encrypts differently — which is why the
/// digest has to be taken before encrypting rather than read back off the file.
class MediaVault {
  MediaVault({SecretStore storage = const KeystoreSecretStore(), Directory? root})
      : _storage = storage,
        _root = root;

  static const keyName = 'media_vault_key_v1';

  /// 12 bytes is the AES-GCM standard nonce length; stored as the file's prefix
  /// so a file is self-describing and no second table has to be kept in step.
  static const nonceLength = 12;

  final SecretStore _storage;
  final Directory? _root;
  final AesGcm _cipher = AesGcm.with256bits();

  /// The address these bytes will be stored under.
  ///
  /// Exposed so a caller can ask "do I already hold this?" **without** writing the
  /// file first — the budget check needs exactly that, because a duplicate costs
  /// no space and must not be refused. One definition, used by [store] too, so the
  /// two can never disagree about what a digest is.
  static String digestOf(Uint8List bytes) =>
      digest.sha256.convert(bytes).toString();

  Future<Directory> _dir() async {
    final base = _root ?? await getApplicationSupportDirectory();
    final dir = Directory(p.join(base.path, 'media'));
    if (!await dir.exists()) await dir.create(recursive: true);
    return dir;
  }

  /// Encrypts [bytes] and returns what the media index needs to remember.
  ///
  /// Idempotent by content: storing the same photo twice overwrites the same
  /// file and reports the same digest, so the caller can treat a repeat as the
  /// row it already has.
  Future<StoredMedia> store(Uint8List bytes, {required String kind}) async {
    final sha = digestOf(bytes);
    final dir = await _dir();
    final file = File(p.join(dir.path, '$sha.bin'));

    final secretKey = SecretKey(await _keyBytes());
    final nonce = _randomNonce();
    final box = await _cipher.encrypt(bytes, secretKey: secretKey, nonce: nonce);
    // nonce ‖ ciphertext ‖ mac — one file, no sidecar.
    await file.writeAsBytes([...box.nonce, ...box.cipherText, ...box.mac.bytes],
        flush: true);

    return StoredMedia(
      sha256: sha,
      path: file.path,
      bytes: bytes.length,
      kind: kind,
    );
  }

  /// Plaintext bytes for upload. Null when the file is gone — a pruned or
  /// hand-deleted file must read as absent rather than throwing into a sync run.
  Future<Uint8List?> read(String path) async {
    final file = File(path);
    if (!await file.exists()) return null;
    final raw = await file.readAsBytes();
    final macLength = _cipher.macAlgorithm.macLength;
    if (raw.length < nonceLength + macLength) return null;
    final box = SecretBox(
      raw.sublist(nonceLength, raw.length - macLength),
      nonce: raw.sublist(0, nonceLength),
      mac: Mac(raw.sublist(raw.length - macLength)),
    );
    final clear = await _cipher.decrypt(box, secretKey: SecretKey(await _keyBytes()));
    return Uint8List.fromList(clear);
  }

  Future<void> delete(String path) async {
    final file = File(path);
    if (await file.exists()) await file.delete();
  }

  Future<List<int>> _keyBytes() async {
    final existing = await _storage.read(keyName);
    if (existing != null && existing.isNotEmpty) return _fromHex(existing);
    final random = Random.secure();
    final bytes = List<int>.generate(32, (_) => random.nextInt(256));
    await _storage.write(keyName, _toHex(bytes));
    return bytes;
  }

  /// Destroys the media key. Remote wipe calls this: without it every stored
  /// file is noise, which is what makes deleting them a tidy-up rather than the
  /// security boundary.
  Future<void> destroyKey() => _storage.delete(keyName);

  List<int> _randomNonce() {
    final random = Random.secure();
    return List<int>.generate(nonceLength, (_) => random.nextInt(256));
  }

  static String _toHex(List<int> bytes) =>
      bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

  static List<int> _fromHex(String hex) => [
        for (var i = 0; i + 1 < hex.length; i += 2)
          int.parse(hex.substring(i, i + 2), radix: 16),
      ];
}

/// What the media index records about one stored file.
class StoredMedia {
  const StoredMedia({
    required this.sha256,
    required this.path,
    required this.bytes,
    required this.kind,
  });

  final String sha256;
  final String path;
  final int bytes;
  final String kind;
}
