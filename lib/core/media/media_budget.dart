import 'dart:io';

import '../db/app_database.dart';
import '../diagnostics/diag_log.dart';
import 'attendance_sheet_queue.dart';
import 'media_vault.dart';

/// The device's media storage budget (M-DATA-005, FR-M-030).
///
/// **Three rules, and the third is the one that matters most:**
///
///  * at [warnFraction] the worker is told, while there is still room to act;
///  * confirmed uploads are pruned automatically, because the server has them;
///  * at 100% **new media is refused and forms are not** — a full disk must never
///    cost somebody the form they are standing in a settlement to fill in.
///
/// That last rule is structural rather than careful: a form answer never reaches
/// [MediaVault], so nothing here is on a capture path at all. The one door new
/// media comes through is [AttendanceSheetQueue.queueSheet], which asks this
/// class, and `test/core/media_budget_test.dart` pins that a full device still
/// takes a submission.
///
/// **"Pruned" is not a stored state, and deliberately so.** A pruned row is a row
/// whose *file* is gone — nothing else. That means no schema change (the media
/// table is at v5 with the columns it needs), no flag that can disagree with the
/// filesystem, and no way for a crash between "delete the file" and "record that
/// I did" to leave a lie behind. Every reading here is taken from the directory,
/// which is also the only number that describes what is actually filling the
/// handset: the ciphertext on disk, not the plaintext byte count the row records.
class MediaBudget {
  MediaBudget(this._db, this._vault, this._diag, {int? budgetBytes})
      : budgetBytes = budgetBytes ?? defaultBudgetBytes;

  final AppDatabase _db;
  final MediaVault _vault;
  final DiagLog _diag;

  /// 500 MB (M-DATA-005). Decimal MB, not MiB: the requirement is a number a
  /// person wrote down for other people to read, and every phone's storage
  /// screen counts the same way.
  static const defaultBudgetBytes = 500 * 1000 * 1000;

  /// The ceiling this instance enforces.
  ///
  /// Overridable **only so a test can fill it**. Every figure here is measured
  /// from real files on a real filesystem — that is the whole point, since the
  /// row's plaintext byte count is not what fills a handset — and a test cannot
  /// write 500 MB to prove a refusal. So the budget shrinks instead of the
  /// accounting being faked, which keeps the code under test identical to the
  /// code that ships.
  final int budgetBytes;

  /// Where the warning starts. Below it the feature is invisible, which is the
  /// point — a banner a worker sees every day is a banner they stop reading.
  static const warnFraction = 0.8;

  /// Usage now, measured from the files themselves.
  Future<MediaUsage> usage() async {
    final rows = await _db.select(_db.mediaIndexEntries).get();
    var used = 0;
    var prunable = 0;
    var held = 0;
    var pruned = 0;
    var waiting = 0;
    var attention = 0;

    for (final row in rows) {
      final onDisk = await _sizeOnDisk(row.path);
      if (onDisk == null) {
        // The row outlived its file: already pruned, or hand-deleted. Either way
        // it occupies no space and must not be counted or offered for pruning.
        pruned++;
        continue;
      }
      used += onDisk;
      held++;
      switch (row.uploadState) {
        case MediaUploadState.parked:
          // The server has it. Safe to delete, and the only thing that is.
          prunable += onDisk;
        case MediaUploadState.needsAttention:
          attention++;
        default:
          waiting++;
      }
    }

    return MediaUsage(
      budgetBytes: budgetBytes,
      usedBytes: used,
      prunableBytes: prunable,
      filesHeld: held,
      filesPruned: pruned,
      waitingCount: waiting,
      attentionCount: attention,
    );
  }

  /// Deletes the local copy of everything the server already holds.
  ///
  /// **Only `parked` rows.** A row still on its way needs its bytes: the uploader
  /// reads the file at step 2, and pruning underneath it would turn a slow upload
  /// into a lost one. A `needsAttention` row is kept for the same reason plus a
  /// better one — somebody may yet fix and resend it, and deleting the evidence
  /// of a sheet that never arrived is the one irreversible thing in this file.
  ///
  /// **The row stays.** It is the dedup key, so a worker who photographs the same
  /// sheet again is told it has already been sent rather than sending it twice,
  /// and the screen can still account for what happened to it.
  Future<PruneResult> prune() async {
    final rows = await _db.select(_db.mediaIndexEntries).get();
    var freed = 0;
    var count = 0;
    for (final row in rows) {
      if (row.uploadState != MediaUploadState.parked) continue;
      final onDisk = await _sizeOnDisk(row.path);
      if (onDisk == null) continue;
      await _vault.delete(row.path);
      freed += onDisk;
      count++;
    }
    if (count > 0) {
      await _diag.info(DiagEvent.mediaPruned, {'files': count, 'freed': freed});
    }
    return PruneResult(freedBytes: freed, filesDeleted: count);
  }

  /// The automatic half, called from a sync run after the drain.
  ///
  /// **Gated on the warn threshold rather than run every time**, so a handset with
  /// room keeps its copies. That is worth something: until the moment a sheet is
  /// pruned, a device that is asked "which sheet was that?" can still answer, and
  /// a wipe still has something to destroy deliberately. Below 80% there is no
  /// reason to spend the deletes, and above it there is no reason to wait for a
  /// worker to press a button.
  ///
  /// It follows the drain and not the batch push, for the reason the drain itself
  /// does: nothing about media may sit in front of a form (Phase 5).
  Future<PruneResult> pruneIfNearFull() async {
    final before = await usage();
    if (!before.warn) return const PruneResult(freedBytes: 0, filesDeleted: 0);
    return prune();
  }

  /// Whether one more file of [bytes] may be stored.
  ///
  /// Asked by [AttendanceSheetQueue] and by nothing else, so the refusal has
  /// exactly one home. Measured against the *incoming* size so the budget cannot
  /// be stepped over by a single large file, rather than discovered afterwards.
  Future<bool> canAccept(int bytes) async {
    final now = await usage();
    return now.usedBytes + bytes <= budgetBytes;
  }

  /// `null` when the file is not there — which is the pruned state.
  Future<int?> _sizeOnDisk(String path) async {
    final file = File(path);
    if (!await file.exists()) return null;
    try {
      return await file.length();
    } catch (_) {
      // Unreadable is not the same as absent, but for an accounting figure it
      // has to be counted as something; zero is the honest answer for a file
      // whose size cannot be established.
      return 0;
    }
  }
}

/// What the device is holding, as the Storage screen and the banner read it.
class MediaUsage {
  const MediaUsage({
    required this.budgetBytes,
    required this.usedBytes,
    required this.prunableBytes,
    required this.filesHeld,
    required this.filesPruned,
    required this.waitingCount,
    required this.attentionCount,
  });

  /// The ceiling these figures are measured against — carried on the value
  /// rather than read from a static, so a screen can render a usage snapshot
  /// without knowing which [MediaBudget] produced it.
  final int budgetBytes;

  final int usedBytes;

  /// How much a prune would free right now.
  final int prunableBytes;

  /// Files still on disk, and rows whose file has already gone.
  final int filesHeld;
  final int filesPruned;

  /// Held files by what they are waiting for — the breakdown FR-M-030 asks for.
  final int waitingCount;
  final int attentionCount;

  double get fraction => budgetBytes == 0 ? 0 : usedBytes / budgetBytes;

  /// Getting full: say so while there is still room to do something about it.
  bool get warn => fraction >= MediaBudget.warnFraction;

  /// Full. New media is refused; forms are untouched.
  bool get full => usedBytes >= budgetBytes;

  int get freeBytes {
    final free = budgetBytes - usedBytes;
    return free < 0 ? 0 : free;
  }
}

class PruneResult {
  const PruneResult({required this.freedBytes, required this.filesDeleted});

  final int freedBytes;
  final int filesDeleted;

  bool get freedAnything => filesDeleted > 0;
}
