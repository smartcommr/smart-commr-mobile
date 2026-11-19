import 'package:uuid/uuid.dart';

import '../db/app_database.dart';

/// Device identity + capture ordering (SAD §7.1).
///
/// `device_id` is minted once per install and pairs with each submission's
/// client_uuid to form the server-side uniqueness key. `seq` is the trusted
/// per-device ordering signal — device clocks are untrusted, so the outbox
/// drains and the server orders by seq, never by `captured_at`.
///
/// Both live in [KvStore] inside the encrypted database: they must survive
/// kill/reboot (AC-M-SYS-020-A) and be destroyed together on remote wipe.
class DeviceIdentityService {
  DeviceIdentityService(this._db);

  final AppDatabase _db;

  static const deviceIdKey = 'device_id';
  static const seqCounterKey = 'seq_counter';

  /// Stable for the lifetime of the install (until remote wipe re-mints).
  Future<String> deviceId() async {
    final existing = await _db.kvGet(deviceIdKey);
    if (existing != null) return existing;
    final id = const Uuid().v7();
    await _db.kvPut(deviceIdKey, id);
    return id;
  }

  /// Strictly monotonic, starting at 1. The read-increment-write runs in a
  /// transaction so concurrent callers can never observe the same value.
  Future<int> nextSeq() => _db.transaction(() async {
        final current =
            int.tryParse(await _db.kvGet(seqCounterKey) ?? '') ?? 0;
        final next = current + 1;
        await _db.kvPut(seqCounterKey, '$next');
        return next;
      });

  /// Last seq handed out (0 if none yet). Diagnostic/read-only.
  Future<int> currentSeq() async =>
      int.tryParse(await _db.kvGet(seqCounterKey) ?? '') ?? 0;
}
