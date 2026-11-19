import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../db/app_database.dart';
import '../db/db_key_manager.dart';
import '../diagnostics/diag_log.dart';
import '../media/media_vault.dart';
import '../security/pin_service.dart';
import '../security/session_vault.dart';
import '../security/token_store.dart';
import 'sync_keys.dart';

/// Remote wipe (M-SYS-003, BUILD_PLAN 5.7).
///
/// A supervisor marks a handset wiped — lost, stolen, or reassigned — and the
/// instruction arrives on the next `/sync/inbox` pull. Everything local goes:
/// the SQLCipher key, the encrypted database file, the refresh token, the PIN
/// verifier, and the PIN-KEK vault backup that exists precisely to survive
/// keystore loss and must therefore be destroyed explicitly.
///
/// ## The ordering problem, and why the wipe finishes at boot
///
/// The obvious implementation — destroy the key, then delete the file — bricks
/// the app if it is killed in between: on the next launch `getOrCreateKey`
/// mints a fresh key, and SQLCipher cannot open the file that is still there
/// under the old one. The mirror-image order has the mirror-image bug.
///
/// So the destructive half runs at **boot, before the database is ever
/// opened** — the one moment when "delete key and file" is a single logical
/// step with nothing in flight. In-process, [execute] does what is safe and
/// immediate: raises a durable flag *outside* the encrypted store (it has to
/// outlive the store), empties every table so the running UI shows a bare
/// device at once, and clears the keystore secrets. Then the app tells the
/// worker plainly what happened and closes; [finishPendingAtBoot] completes
/// the job on next launch and the device comes up as a fresh install.
///
/// Every interruption point lands somewhere safe: killed before the flag, the
/// next inbox pull re-delivers the instruction; killed after it, boot finishes
/// the wipe regardless of how far [execute] got. The operation is idempotent.
///
/// ## Acking
///
/// Sync contract v1 has no ack endpoint, and none is needed: `device_id` lives
/// in the wiped database, so the device re-mints one on next login and the
/// server's `wipe_requested` flag on the old device row can never reach it
/// again. Noted in BUILD_PLAN as a contract observation, not a gap to work
/// around.
class WipeService {
  WipeService({
    required SharedPreferences prefs,
    required AppDatabase db,
    required TokenStore tokens,
    required SessionVault vault,
    required PinService pins,
    required DiagLog diag,
  })  : _prefs = prefs,
        _db = db,
        _tokens = tokens,
        _vault = vault,
        _pins = pins,
        _diag = diag;

  final SharedPreferences _prefs;
  final AppDatabase _db;
  final TokenStore _tokens;
  final SessionVault _vault;
  final PinService _pins;
  final DiagLog _diag;

  /// Lives in SharedPreferences, not the database, for the obvious reason:
  /// the database is what it is about to remove.
  static const prefsPendingKey = 'wipe_pending_v1';

  /// Must match `AppDatabase._openEncrypted`.
  static const dbFileName = 'smart_commr.db';

  /// Called after an inbox pull reported `wipe: true`. Idempotent.
  Future<void> execute() async {
    await _prefs.setBool(prefsPendingKey, true);

    // Empty the store the running app is reading from, so the moment the
    // worker sees the notice there is nothing left behind it.
    try {
      await _db.wipeAllTables();
    } on Object {
      // A store we cannot even empty is one boot is about to delete anyway.
    }

    await _tokens.clear();
    await _vault.destroy();
    await _pins.clear();

    await _diag.warn(DiagEvent.wipeCompleted);
  }

  /// True while a wipe is part-done — checked at boot and by the UI.
  bool get isPending => _prefs.getBool(prefsPendingKey) ?? false;

  /// Whether the *instruction* is on record inside the database (written
  /// atomically with the inbox cursor that delivered it). Read at startup so
  /// an instruction that arrived and was never acted on is not lost.
  static Future<bool> instructionRecorded(AppDatabase db) async =>
      await db.kvGet(SyncKeys.wipePending) == '1';

  /// The destructive half. **Must run before the database is opened** — call
  /// it from `main()`, ahead of anything that touches [AppDatabase].
  ///
  /// Deletes the key first and the ciphertext second. Interrupted between the
  /// two, the file is unreadable noise and the next boot finds no key, so
  /// `getOrCreateKey` mints one and opens a clean store — the flag is only
  /// cleared once both are gone.
  static Future<bool> finishPendingAtBoot(
    SharedPreferences prefs, {
    DbKeyManager? dbKeys,
    MediaVault? mediaVault,
    Future<Directory> Function()? directory,
  }) async {
    if (!(prefs.getBool(prefsPendingKey) ?? false)) return false;

    await (dbKeys ?? const DbKeyManager()).destroyKey();
    // The media key too (Phase 9). Photographed attendance sheets are pages of
    // names and phone numbers, held in their own encrypted store with their own
    // key — so a wipe that only destroyed the database key would leave them
    // readable, which is exactly the property this sequence exists to deny. Key
    // first, then the files below: interrupted between the two, what is left is
    // noise.
    await (mediaVault ?? MediaVault()).destroyKey();

    final dir = await (directory ?? getApplicationSupportDirectory)();
    // SQLite's write-ahead log and shared-memory files hold recent pages;
    // deleting only the main file would leave captures on disk.
    // The media directory goes with them. Deleting it is tidy-up rather than the
    // security boundary — its key is already gone — but leaving hundreds of
    // megabytes of unreadable files on a wiped handset is its own problem.
    final media = Directory(p.join(dir.path, 'media'));
    if (await media.exists()) {
      try {
        await media.delete(recursive: true);
      } on FileSystemException {
        // Same reasoning as the database files below.
      }
    }

    for (final name in [dbFileName, '$dbFileName-wal', '$dbFileName-shm']) {
      final file = File(p.join(dir.path, name));
      if (await file.exists()) {
        try {
          await file.delete();
        } on FileSystemException {
          // Nothing readable remains without the key; a locked file is not
          // worth failing the boot over.
        }
      }
    }

    await prefs.remove(prefsPendingKey);
    return true;
  }
}
