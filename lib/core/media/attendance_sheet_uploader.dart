import 'dart:convert';

import 'package:drift/drift.dart';

import '../constants/submission_state.dart';
import '../db/app_database.dart';
import '../diagnostics/diag_log.dart';
import '../network/api_client.dart';
import '../network/api_exception.dart';
import '../sync/backoff.dart';
import 'activity_photo_queue.dart';
import 'attendance_sheet_queue.dart';
import 'media_vault.dart';

/// The sync half of MON-04's paper path: handing a queued sheet to the server
/// (M-MON04-030, FR-M-042, contract §7.7).
///
/// **Only the sync engine may hold this.** It is the half that owns an
/// `ApiClient`, and it is a separate file from [AttendanceSheetQueue] so that
/// "no capture flow gained a network call" is a fact about the import graph
/// rather than a claim about method bodies — see the note on the queue.
///
/// Four calls, and **none of them is idempotent by content**, so each one's
/// result is written down before the next is attempted:
///
///   1. `POST /media/uploads`   → `serverMediaId` + a presigned PUT url   (per page)
///   2. `PUT <url>`             → the bytes, straight to object storage   (per page)
///   3. `POST …/confirm`        → the server stats the object             (per page)
///   4. `POST /api/v1/attendance-sheets` → `parkedRecordId`               (per BUNDLE)
///
/// **Steps 1–3 are per page and step 4 is per bundle** (phase 41). A sheet runs to
/// continuation pages — the real Dambam payment form is sixteen — so the bytes go up
/// independently, and a page that fails is retried on its own rather than costing the
/// fifteen beside it; then the pages are handed in **together** as `source_images`,
/// because the server takes one bundle and gives back one record. A page confirmed
/// after the record exists is appended to it, not parked as a second sheet.
///
/// Step 4 in particular creates a row every time it succeeds — it is not a sync
/// record and has no `client_uuid` — so a blind retry hands the same sheet in twice.
/// The stored ids are therefore the state machine: a row that already has a
/// `parkedRecordId` is done, and one that has a `serverMediaId` never asks for a
/// second one.
///
/// Not resumable, and that is the server's shape rather than a shortcut: the
/// upload is a single presigned PUT whose url expires in ≤15 minutes (P-ADR-008).
/// A poor link means starting again from step 1 with a fresh url — never
/// retrying a stale one.
///
/// **And it is staying that way.** Phase 11.2 set out to build the chunked-upload
/// counterpart and measured the storage layer first: S3-compatible multipart
/// requires every part but the last to be ≥5 MiB (this stack's MinIO rejects
/// 4 MiB with `EntityTooSmall`), so a ~200 KB sheet — 184–231 KB measured on a
/// handset in 11.1 — is a **single part**, i.e. exactly this PUT with three extra
/// round trips and no resumability. Sub-5 MiB resumability would need per-chunk
/// objects plus server-side assembly; not built, revisit on pilot data. So the
/// bounded retry with a fresh url below is not a placeholder — it is the answer.
/// M-SYS-031's wording was re-scoped to match; see D18 in
/// docs/BACKEND_SCORING_FIXES.md. The storage budget is still Phase 11.3.
class AttendanceSheetUploader {
  AttendanceSheetUploader(this._db, this._api, this._vault, this._diag);

  final AppDatabase _db;
  final ApiClient _api;
  final MediaVault _vault;
  final DiagLog _diag;

  static const uploadsPath = '/api/v1/media/uploads';
  // Bare `/api/v1/`, not `/api/v1/monitoring/…`: the monitoring module's routes
  // are mounted at the API root (see its urls.py header), so every path there
  // carries its full prefix already. Guessing the module name into the URL is
  // silent — the request 404s into the SPA catch-all and comes back as a **CSRF
  // 403**, which reads like an auth bug and is not one. Only an end-to-end run
  // catches it: the server tests call the service directly, and the Dart tests
  // script a fake adapter keyed on whatever path this constant says.
  static const sheetsPath = '/api/v1/attendance-sheets';

  /// Retries before a sheet is surfaced for a person to look at. Bounded for the
  /// reason the push queue is: an unbounded retry on a record the server will
  /// never accept is a battery leak that also hides the problem.
  static const maxAttempts = 6;

  /// Whether this row is a page a drain would attempt right now: a photograph,
  /// not already handed in ([MediaUploadState.parked]), not waiting for a person
  /// ([MediaUploadState.needsAttention]), and past its backoff.
  ///
  /// Public, and shared with [dueCount], because the sync engine has to ask the
  /// same question *before* it decides whether this run is worth making — see
  /// the work check in `DefaultSyncEngine._run`. Two readers, one predicate: a
  /// run that believed there was nothing to send while this method disagreed is
  /// exactly how a photographed sheet sat on a handset for days.
  static bool isDue(MediaIndexEntry row, DateTime at) {
    if (row.kind != kMediaKindPhoto && row.kind != kMediaKindActivityPhoto) return false;
    if (row.uploadState == MediaUploadState.parked) return false;
    if (row.uploadState == MediaUploadState.needsAttention) return false;
    final due = row.nextAttemptAt;
    return due == null || !due.isAfter(at);
  }

  /// How many pages a run would attempt right now — the media half of "is there
  /// anything to send", asked without sending anything.
  ///
  /// Pages rather than bundles, deliberately: the caller only ever compares it
  /// with zero, and counting bundles would mean grouping every row to answer a
  /// question that does not need it.
  Future<int> dueCount({DateTime? now}) async {
    final at = now ?? DateTime.now();
    final rows = await _db.select(_db.mediaIndexEntries).get();
    final held = await _heldBack();
    return rows.where((row) => isDue(row, at) && !held.contains(row.submissionId)).length;
  }

  /// Reports whose pictures must wait (Phase 27): the ones still a draft on this
  /// handset. A picture of a report nobody has filed yet is not evidence of anything,
  /// and spending the worker's data on one they may still discard is waste — so its
  /// bytes do not move until the report itself has been queued.
  ///
  /// A report whose row is gone (deleted locally) holds its pictures back too, for
  /// ever: there is nothing on the server for them to belong to.
  Future<Set<String?>> _heldBack() async {
    final rows = await (_db.select(_db.mediaIndexEntries)..where((t) => t.kind.equals(kMediaKindActivityPhoto))).get();
    final ids = {for (final row in rows) if (row.submissionId != null) row.submissionId!};
    if (ids.isEmpty) return const {};
    final reports = await (_db.select(_db.submissions)..where((t) => t.id.isIn(ids))).get();
    final ready = {
      for (final r in reports)
        if (r.state != SubmissionState.draft.name && r.state != SubmissionState.queued.name) r.id,
    };
    return {for (final id in ids) if (!ready.contains(id)) id};
  }

  /// Drains everything eligible. Returns how many **sheets** reached the server —
  /// bundles, not photographs, because one sheet of sixteen pages is one record.
  ///
  /// Called from a sync run, after the batch push: a form is worth more than a
  /// photograph of one, so forms go first and a slow upload can never hold the
  /// outbox behind it — the head-of-line lesson from Phase 5.
  ///
  /// **Two passes, and the split is the phase-41 design.** Getting bytes to storage is
  /// per *page* (steps 1–3), so sixteen pages upload independently and a page that
  /// fails is retried alone on the next run — nobody re-photographs a sheet because
  /// page 14 dropped. Handing the sheet *in* is per *bundle* (step 4), because the
  /// server takes the pages together and gives back one record.
  Future<int> drain({DateTime? now}) async {
    final at = now ?? DateTime.now();
    final rows = await _db.select(_db.mediaIndexEntries).get();

    // Pass one: every eligible page's bytes, as far as `confirmed`. An activity
    // picture waits for its report to have been pushed (see [_heldBack]).
    final held = await _heldBack();
    for (final row in rows) {
      if (!isDue(row, at)) continue;
      if (row.kind == kMediaKindActivityPhoto && held.contains(row.submissionId)) continue;
      await _advanceMedia(row);
    }

    // Pass two: hand in the bundles that are ready. Re-read, because pass one moved
    // states and the decision below is about the bundle as it now stands.
    final fresh = await _db.select(_db.mediaIndexEntries).get();
    final bundles = <String, List<MediaIndexEntry>>{};
    for (final row in fresh) {
      if (row.kind != kMediaKindPhoto) continue;
      bundles.putIfAbsent(bundleIdOf(row), () => []).add(row);
    }
    var handedIn = 0;
    for (final pages in bundles.values) {
      if (await _handIn(pages)) handedIn++;
    }

    // Pass three (Phase 27): an Activity Report's pictures, per report. Not counted
    // in the return value, which is sheets — a picture is not one.
    final pictures = <String, List<MediaIndexEntry>>{};
    for (final row in fresh) {
      if (row.kind != kMediaKindActivityPhoto || row.submissionId == null) continue;
      if (row.uploadState != MediaUploadState.confirmed) continue;
      pictures.putIfAbsent(row.submissionId!, () => []).add(row);
    }
    for (final entry in pictures.entries) {
      if (held.contains(entry.key)) continue;
      await _handInPictures(entry.key, entry.value);
    }
    return handedIn;
  }

  /// Step 4 for an Activity Report's pictures (contract §7.18): every confirmed
  /// picture of one report, in the worker's order, with the anchor read from the
  /// report's own payload. The server's link is `report_client_uuid` — the report's
  /// id on this handset — and the call is idempotent per picture, so a retry after a
  /// lost response creates nothing twice.
  Future<void> _handInPictures(String submissionId, List<MediaIndexEntry> rows) async {
    final report = await (_db.select(_db.submissions)..where((t) => t.id.equals(submissionId))).getSingleOrNull();
    if (report == null) return;
    final payload = jsonDecode(report.payloadJson) as Map<String, dynamic>;
    rows.sort((a, b) => positionOf(a).compareTo(positionOf(b)));
    final source = (payload['activity_source_kind'] as String?)?.trim();
    final rowId = (payload['activity_source_id'] as String?)?.trim();
    final community = report.communityId ?? (payload['community'] as String?);
    try {
      await _api.postEnvelope(kParkActivityPhotos, {
        'media_ids': [for (final row in rows) row.serverMediaId],
        'captions': [for (final row in rows) captionOf(row)],
        'report_client_uuid': submissionId,
        'community': community,
        if (report.projectId != null) 'project': report.projectId,
        'activity_title': (payload['activity_title'] as String?) ?? '',
        if (source != null && source.isNotEmpty) 'activity_source': source,
        if (rowId != null && rowId.isNotEmpty && source != 'unplanned') 'activity_row_id': rowId,
        'position_offset': positionOf(rows.first),
      });
      for (final row in rows) {
        await _write(
            row,
            const MediaIndexEntriesCompanion(
              parkedRecordId: Value(kParkActivityPhotos),
              uploadState: Value(MediaUploadState.parked),
              lastError: Value(null),
              nextAttemptAt: Value(null),
            ));
      }
      await _diag.info(DiagEvent.mediaSheetParked, {'pictures': rows.length});
    } on ApiException catch (e) {
      for (final row in rows) {
        await _recordFailure(row, e.serverMessage ?? e.kind.name, permanent: _isPermanent(e));
      }
    } catch (e) {
      for (final row in rows) {
        await _recordFailure(row, e.toString(), permanent: false);
      }
    }
  }

  /// Steps 1–3 for one page: ask for an upload, PUT the bytes, confirm.
  ///
  /// Stops at `confirmed`. Parking is [_handIn]'s, because it is the bundle's business
  /// and not this page's.
  Future<void> _advanceMedia(MediaIndexEntry row) async {
    try {
      var current = row;
      if (current.serverMediaId == null) {
        current = await _requestUpload(current);
      }
      if (current.uploadState == MediaUploadState.pending) {
        current = await _putBytes(current);
        // The presigned url had expired, so `_putBytes` cleared the media id
        // rather than PUT to a dead link. Ask for a fresh one and go again in the
        // same pass — otherwise a sheet needs two sync runs to make one step, and
        // on a handset that syncs twice a day that is a sheet stuck for a day.
        if (current.serverMediaId == null) {
          current = await _requestUpload(current);
          current = await _putBytes(current);
        }
      }
      if (current.uploadState == MediaUploadState.uploaded) {
        await _confirm(current);
      }
    } on ApiException catch (e) {
      // The raw server message, kept for the "details" line only — the worker
      // reads the localized state, never this (M-UI-006).
      await _recordFailure(row, e.serverMessage ?? e.kind.name, permanent: _isPermanent(e));
    } catch (e) {
      // A local failure (the file is gone, the keystore refused) is not the
      // server's fault and must not be retried forever either.
      await _recordFailure(row, e.toString(), permanent: false);
    }
  }

  /// Hands one bundle in, or appends to it. True when a record was created.
  ///
  /// The rule about *when* is the interesting part:
  ///
  ///   * a page still on its way holds the bundle back. Parking half a sheet and
  ///     appending the rest would work, but it would show finance a fifteen-page
  ///     disbursement that is silently still growing;
  ///   * a page that has **run out of retries** does not hold it back. Otherwise one
  ///     unreadable photograph strands the fifteen good pages for ever, which is the
  ///     opposite of what per-page upload was for. The bundle goes in without it and
  ///     that page is surfaced for the worker to re-shoot;
  ///   * a page confirmed **after** the bundle was handed in is **appended** to the
  ///     record rather than parked as a new sheet. That is the re-shot page, and the
  ///     sixteenth page a handset could not get up before the signal went.
  Future<bool> _handIn(List<MediaIndexEntry> pages) async {
    final ordered = [...pages]..sort((a, b) => pageNumberOf(a).compareTo(pageNumberOf(b)));
    final recordId = ordered.map((row) => row.parkedRecordId).firstWhere((id) => id != null, orElse: () => null);
    final ready = [
      for (final row in ordered)
        if (row.uploadState == MediaUploadState.confirmed) row,
    ];
    if (ready.isEmpty) return false;

    if (recordId == null) {
      final waiting = ordered.any((row) =>
          row.uploadState == MediaUploadState.pending || row.uploadState == MediaUploadState.uploaded);
      if (waiting) return false;
      return _park(ready);
    }
    await _append(recordId, ready);
    return false; // an append extends a record; it does not create one
  }

  Future<MediaIndexEntry> _requestUpload(MediaIndexEntry row) async {
    final envelope = await _api.postEnvelope(uploadsPath, {
      'filename': '${row.sha256}.jpg',
      'mime': 'image/jpeg',
      'size': row.bytes,
      'kind': 'image',
      // Sent because the contract accepts it, and it is a **provenance claim
      // about the bytes this device uploaded** — not an integrity check on what
      // the server ends up storing, and it cannot become one.
      //
      // The earlier note here said the server "does not verify it today", which
      // implied it could start. It cannot: `media_svc.process_image` EXIF-strips
      // every image after `confirm` and **writes the re-encoded object back over
      // the same key**, updating `size` and leaving `sha256` alone. Measured on a
      // real photograph in Phase 11.1 — 207 566 bytes sent, 231 291 stored, same
      // digest recorded. So a digest check against storage would fail for every
      // image on the instance, and could not tell a re-encode from a corruption.
      // Written up as D16 in docs/BACKEND_SCORING_FIXES.md.
      'sha256': row.sha256,
    });
    final data = (envelope.data as Map<String, dynamic>?) ?? const {};
    final mediaId = data['id'] as String?;
    final url = data['upload_url'] as String?;
    if (mediaId == null || url == null) {
      throw StateError('The server did not return an upload url.');
    }
    return _write(row, MediaIndexEntriesCompanion(
      serverMediaId: Value(mediaId),
      uploadState: const Value(MediaUploadState.pending),
      lastError: const Value(null),
    ), pendingUrl: url);
  }

  Future<MediaIndexEntry> _putBytes(MediaIndexEntry row) async {
    final url = _urlFor(row.sha256);
    final bytes = await _vault.read(row.path);
    if (bytes == null) {
      // The file has gone. Nothing can be uploaded, and pretending otherwise
      // would retry an empty PUT forever.
      throw StateError('The photograph is no longer on the device.');
    }
    if (url == null) {
      // The presigned url expired before we got to it (≤15 minutes). Ask for a
      // fresh one rather than retrying a dead link — this is the whole reason the
      // url is not persisted.
      return _write(row, const MediaIndexEntriesCompanion(
        serverMediaId: Value(null),
        uploadState: Value(MediaUploadState.pending),
      ));
    }
    await _api.putBytesToUrl(url, bytes, contentType: 'image/jpeg');
    return _write(
        row, const MediaIndexEntriesCompanion(uploadState: Value(MediaUploadState.uploaded)));
  }

  Future<MediaIndexEntry> _confirm(MediaIndexEntry row) async {
    await _api.postEnvelope('$uploadsPath/${row.serverMediaId}/confirm', null);
    return _write(row,
        const MediaIndexEntriesCompanion(uploadState: Value(MediaUploadState.confirmed)));
  }

  /// Step 4 — the bundle becomes one record on the server.
  ///
  /// `source_images` carries every page in order, so sixteen photographs of one
  /// register are one extract, one review and one session or payment sheet. The id
  /// comes back once and is written onto **every** page of the bundle: that id is the
  /// state machine, and a page that lost it would be handed in a second time.
  Future<bool> _park(List<MediaIndexEntry> pages) async {
    final first = pages.first;
    final context = _contextFor(first);
    // The destination and the bundle keys travel with the row and are **removed** here
    // rather than sent: the server never asked for a routing hint, and a stray key in a
    // request body is how a contract quietly grows a field nobody documented. A row
    // queued before those keys existed is a one-page attendance sheet, which is what it
    // was.
    final body = Map<String, dynamic>.from(context)
      ..remove(kParkPathKey)
      ..remove(kBundleKey)
      ..remove(kPageKey);
    final path = (context[kParkPathKey] as String?) ?? sheetsPath;
    try {
      final envelope = await _api.postEnvelope(path, {
        ...body,
        'source_images': [for (final row in pages) row.serverMediaId],
      });
      final data = (envelope.data as Map<String, dynamic>?) ?? const {};
      final parkedId = data['id'] as String?;
      // Written before anything else happens. Step 4 is the one call that creates a
      // row per success, so losing this id means handing the sheet in twice.
      for (final row in pages) {
        await _write(
            row,
            MediaIndexEntriesCompanion(
              parkedRecordId: Value(parkedId),
              uploadState: const Value(MediaUploadState.parked),
              lastError: const Value(null),
              nextAttemptAt: const Value(null),
            ));
      }
      await _diag.info(DiagEvent.mediaSheetParked, {'pages': pages.length});
      return true;
    } on ApiException catch (e) {
      // The refusal belongs to the whole bundle: the body it rejected is the bundle's
      // header, so retrying one page of it would ask the same question again.
      for (final row in pages) {
        await _recordFailure(row, e.serverMessage ?? e.kind.name, permanent: _isPermanent(e));
      }
      return false;
    } catch (e) {
      for (final row in pages) {
        await _recordFailure(row, e.toString(), permanent: false);
      }
      return false;
    }
  }

  /// A page that arrived after its bundle was handed in — the re-shot page, or the
  /// sixteenth a handset could not get up before the signal went (contract §7.7/§7.14).
  ///
  /// The server allows this from the device that parked the bundle, but only while
  /// nobody has started transcribing it. Once a reviewer is in, the append comes back
  /// `FORBIDDEN` — permanent, so the page stops retrying and is surfaced to the worker
  /// with the reason rather than looping against a window that has closed.
  Future<void> _append(String recordId, List<MediaIndexEntry> pages) async {
    final path = appendPathFor(parkPathOf(pages.first), recordId);
    try {
      await _api.postEnvelope(path, {
        'source_images': [for (final row in pages) row.serverMediaId],
      });
      for (final row in pages) {
        await _write(
            row,
            MediaIndexEntriesCompanion(
              parkedRecordId: Value(recordId),
              uploadState: const Value(MediaUploadState.parked),
              lastError: const Value(null),
              nextAttemptAt: const Value(null),
            ));
      }
      await _diag.info(DiagEvent.mediaSheetParked, {'appended': pages.length});
    } on ApiException catch (e) {
      for (final row in pages) {
        await _recordFailure(row, e.serverMessage ?? e.kind.name, permanent: _isPermanent(e));
      }
    } catch (e) {
      for (final row in pages) {
        await _recordFailure(row, e.toString(), permanent: false);
      }
    }
  }

  Map<String, dynamic> _contextFor(MediaIndexEntry row) => row.contextJson == null
      ? const <String, dynamic>{}
      : jsonDecode(row.contextJson!) as Map<String, dynamic>;

  /// Forgets the retry *deferral* on everything still in flight, without touching
  /// attempt counts or reviving anything exhausted.
  ///
  /// Called when the radio comes back. The engine already does this for its own
  /// ladder — `_retryStep = 0` on a reconnect, because "a worker who just walked
  /// into coverage" should not wait out a step earned in a dead spot — and the
  /// same reasoning simply had not been applied to media rows, which carry their
  /// own `nextAttemptAt` up to 30 minutes out. So a handset back on a network
  /// could sit there, online, not sending.
  ///
  /// Deliberately **not** a revival: an exhausted page stays exhausted, because a
  /// radio event is not new evidence about a sheet the server refused. Only the
  /// worker's "Send again" says that.
  Future<int> clearDeferrals() async {
    final rows = await _db.select(_db.mediaIndexEntries).get();
    var cleared = 0;
    for (final row in rows) {
      if (row.kind != kMediaKindPhoto && row.kind != kMediaKindActivityPhoto) continue;
      if (row.uploadState == MediaUploadState.parked) continue;
      if (row.uploadState == MediaUploadState.needsAttention) continue;
      if (row.nextAttemptAt == null) continue;
      await (_db.update(_db.mediaIndexEntries)
            ..where((t) => t.sha256.equals(row.sha256)))
          .write(const MediaIndexEntriesCompanion(nextAttemptAt: Value(null)));
      cleared++;
    }
    return cleared;
  }

  Future<void> _recordFailure(MediaIndexEntry row, String reason,
      {required bool permanent}) async {
    final attempts = row.attemptCount + 1;
    final exhausted = permanent || attempts >= maxAttempts;
    await _write(
        row,
        MediaIndexEntriesCompanion(
          attemptCount: Value(attempts),
          lastError: Value(reason),
          uploadState:
              exhausted ? const Value(MediaUploadState.needsAttention) : const Value.absent(),
          nextAttemptAt:
              exhausted
                  ? const Value(null)
                  : Value(DateTime.now().add(const Backoff().delayFor(attempts))),
        ));
    await _diag.warn(DiagEvent.mediaSheetFailed,
        {'attempts': attempts, 'exhausted': exhausted});
  }

  /// A rejection the server will give again for the same bytes. Retrying it is
  /// the poison-record shape Phase 5 spent a week on.
  bool _isPermanent(ApiException e) =>
      e.errorCode == 'VALIDATION_ERROR' || e.errorCode == 'FORBIDDEN';

  /// Presigned urls live in memory only. They expire in ≤15 minutes, so a stored
  /// one is a trap: the device is offline for days by design, and a url read back
  /// from disk is dead on arrival.
  final Map<String, String> _urls = {};

  String? _urlFor(String sha) => _urls.remove(sha);

  Future<MediaIndexEntry> _write(
    MediaIndexEntry row,
    MediaIndexEntriesCompanion changes, {
    String? pendingUrl,
  }) async {
    if (pendingUrl != null) _urls[row.sha256] = pendingUrl;
    await (_db.update(_db.mediaIndexEntries)
          ..where((t) => t.sha256.equals(row.sha256)))
        .write(changes);
    // `?? row`: the worker can discard a sheet while a run is uploading it, and a
    // row that has gone must end this page's pass quietly rather than throw out of
    // the whole drain.
    return await mediaRowFor(_db, row.sha256) ?? row;
  }
}
