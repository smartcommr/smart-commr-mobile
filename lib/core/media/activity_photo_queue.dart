import 'dart:convert';

import 'package:drift/drift.dart';

import '../db/app_database.dart';
import '../diagnostics/diag_log.dart';
import 'attendance_sheet_queue.dart';
import 'media_budget.dart';
import 'media_vault.dart';

/// The `kind` a media row carries when it is a picture of an activity (Phase 27).
///
/// Its own kind rather than [kMediaKindPhoto], because everything that reads
/// `photo` means *a photographed sheet* — the Photos screen lists them as sheets
/// waiting to be transcribed, and the uploader bundles them into extracts. A
/// picture of a community meeting is neither, and must not appear in either place.
const kMediaKindActivityPhoto = 'activity_photo';

/// Where activity pictures are handed in (contract §7.18).
const kParkActivityPhotos = '/api/v1/activity-photos';

/// The caption a worker gave a picture, and its place in the report — both kept in
/// `contextJson`, because neither is worth a schema migration.
const kCaptionKey = 'caption';
const kPositionKey = 'position';

/// Most pictures one Activity Report carries — the server's own limit per call.
const kMaxActivityPhotos = 20;

String captionOf(MediaIndexEntry row) => (_contextOf(row)[kCaptionKey] as String?) ?? '';

int positionOf(MediaIndexEntry row) {
  final value = _contextOf(row)[kPositionKey];
  return value is int ? value : 0;
}

Map<String, dynamic> _contextOf(MediaIndexEntry row) => row.contextJson == null
    ? <String, dynamic>{}
    : jsonDecode(row.contextJson!) as Map<String, dynamic>;

/// The capture half of an Activity Report's pictures (Phase 27, backend phase 49).
///
/// The same discipline as [AttendanceSheetQueue], and for the same reason: this file
/// does not import `api_client.dart`, so the "no capture flow makes a network call"
/// invariant stays a property of the import graph. The screen writes here; only the
/// uploader, from a sync run, reads these rows back out to the server.
///
/// A picture is tied to its report by `submissionId` — the draft's id, which **is**
/// the push record's `client_uuid` — so the server can find the report the picture
/// belongs to without the form carrying a media key (contract §7.18). The activity
/// anchor is *not* copied here: it is read from the report's payload at hand-in time,
/// so a worker who changes the plan row after taking the pictures sends the right one.
class ActivityPhotoQueue {
  ActivityPhotoQueue(this._db, this._vault, this._diag, this._budget);

  final AppDatabase _db;
  final MediaVault _vault;
  final DiagLog _diag;
  final MediaBudget _budget;

  /// Every picture held for one report, in the order the worker arranged them.
  Future<List<MediaIndexEntry>> photosFor(String submissionId) async {
    final rows = await (_db.select(_db.mediaIndexEntries)
          ..where((t) =>
              t.submissionId.equals(submissionId) & t.kind.equals(kMediaKindActivityPhoto)))
        .get();
    rows.sort((a, b) => positionOf(a).compareTo(positionOf(b)));
    return rows;
  }

  /// Stores one picture for a report. Budget-checked here and nowhere else, as
  /// [AttendanceSheetQueue.queueSheet] is, and for the same reason.
  Future<QueueResult> add(String submissionId, Uint8List bytes, {String caption = ''}) async {
    final held = await photosFor(submissionId);
    final sha = MediaVault.digestOf(bytes);
    if (held.any((row) => row.sha256 == sha)) {
      return QueueResult(QueueOutcome.duplicate, sha);
    }
    if (await mediaRowFor(_db, sha) != null) {
      // The same bytes are already held for something else — a sheet, or another
      // report. The digest is the row's key, so a second row cannot exist.
      return QueueResult(QueueOutcome.duplicate, sha);
    }
    if (!await _budget.canAccept(bytes.length)) {
      await _diag.warn(DiagEvent.mediaBudgetFull, {'bytes': bytes.length});
      return const QueueResult(QueueOutcome.budgetFull, null);
    }
    final stored = await _vault.store(bytes, kind: kMediaKindActivityPhoto);
    final next = held.isEmpty ? 0 : held.map(positionOf).reduce((a, b) => a > b ? a : b) + 1;
    await _db.into(_db.mediaIndexEntries).insert(
          MediaIndexEntriesCompanion.insert(
            sha256: stored.sha256,
            path: stored.path,
            kind: kMediaKindActivityPhoto,
            submissionId: Value(submissionId),
            uploadState: MediaUploadState.pending,
            bytes: stored.bytes,
            createdAt: DateTime.now(),
            contextJson: Value(jsonEncode({
              kParkPathKey: kParkActivityPhotos,
              kCaptionKey: caption.trim(),
              kPositionKey: next,
            })),
          ),
        );
    return QueueResult(QueueOutcome.stored, stored.sha256);
  }

  /// A picture's caption. Refused once it has been handed in: the server holds the
  /// caption it was sent, and a local edit would quietly disagree with it.
  Future<bool> setCaption(String sha, String caption) async {
    final row = await mediaRowFor(_db, sha);
    if (row == null || row.uploadState == MediaUploadState.parked) return false;
    final context = _contextOf(row)..[kCaptionKey] = caption.trim();
    await (_db.update(_db.mediaIndexEntries)..where((t) => t.sha256.equals(sha)))
        .write(MediaIndexEntriesCompanion(contextJson: Value(jsonEncode(context))));
    return true;
  }

  /// Removes a picture the worker no longer wants. Refused once handed in, for the
  /// reason [setCaption] is.
  Future<bool> remove(String sha) async {
    final row = await mediaRowFor(_db, sha);
    if (row == null || row.kind != kMediaKindActivityPhoto) return false;
    if (row.uploadState == MediaUploadState.parked) return false;
    await (_db.delete(_db.mediaIndexEntries)..where((t) => t.sha256.equals(sha))).go();
    await _vault.delete(row.path);
    return true;
  }

  /// Everything held for a report that will never be sent — a discarded draft, or a
  /// record deleted locally. Rows and files both, so a discarded report does not
  /// leave its pictures counting against the media budget.
  Future<int> purgeFor(String submissionId) async {
    final rows = await photosFor(submissionId);
    for (final row in rows) {
      await (_db.delete(_db.mediaIndexEntries)..where((t) => t.sha256.equals(row.sha256))).go();
      await _vault.delete(row.path);
    }
    return rows.length;
  }

  /// The decrypted bytes of a held picture, for a thumbnail. Null once pruned.
  Future<Uint8List?> bytesOf(MediaIndexEntry row) => _vault.read(row.path);
}
