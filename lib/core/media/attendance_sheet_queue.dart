import 'dart:convert';
import 'dart:math';

import 'package:drift/drift.dart';

import '../db/app_database.dart';
import '../diagnostics/diag_log.dart';
import 'media_budget.dart';
import 'media_vault.dart';

/// Upload states a media row moves through. Names the step that has *finished*,
/// so a crash between two steps resumes rather than restarts.
///
/// Lives on the capture side because this is the vocabulary the *screen* reads —
/// [AttendanceSheetUploader] is the only thing that advances a row through them,
/// but the worker is the one who has to be told which one a sheet is in.
abstract final class MediaUploadState {
  static const pending = 'pending';
  static const uploaded = 'uploaded';
  static const confirmed = 'confirmed';
  static const parked = 'parked';
  static const needsAttention = 'attention';
}

/// The `kind` a media row carries when it is a photographed sheet.
const kMediaKindPhoto = 'photo';

/// Where a queued sheet is handed in — the endpoint step 4 POSTs to.
///
/// Two kinds of paper reach the server through this one queue now: MON-04's
/// attendance sheet and REP-03's payment sheet (contract §7.7 and §7.14). They differ
/// only in destination, so the destination travels with the row.
///
/// Carried inside `contextJson` under a key the uploader **removes before sending**,
/// rather than as its own column: a column means a schema migration and a new
/// generated-migration fixture for one string, and rather than as a plain body field
/// because a routing hint is not something the server asked for. Rows queued before
/// this existed carry no key and default to attendance, which is what they are.
const kParkPathKey = '_park_path';
const kParkAttendanceSheet = '/api/v1/attendance-sheets';
const kParkPaymentSheet = '/api/v1/payment-sheets';

/// Which **bundle** a photograph belongs to, and where in it — phase 41.
///
/// A CoMM-R sheet is not one page. The real payment form this came from,
/// `1.1.9 Dambam WDC Deployment`, is **160 payees over sixteen photographs of one
/// activity**, each page re-copying the same header. Handed in as sixteen separate
/// sheets it became sixteen records on the server, and on the payment route fifteen of
/// them were then unpayable — so the pages of one sheet have to arrive knowing they
/// belong together.
///
/// Carried in `contextJson` beside [kParkPathKey] and **removed before sending**, for
/// the same reasons: a column means a schema migration and a new generated-migration
/// fixture for two values, and neither is a field the server asked for. A row queued
/// before these existed carries neither key and is a one-page bundle of its own, which
/// is exactly what it is.
const kBundleKey = '_bundle';
const kPageKey = '_page';

/// Where an extra page is appended once its bundle has already been handed in.
///
/// Derived from the park path rather than stored: they are two views of one fact, and
/// a row that carried both could disagree with itself.
String appendPathFor(String parkPath, String recordId) => switch (parkPath) {
      kParkPaymentSheet => '/api/v1/payment-extracts/$recordId/pages',
      _ => '/api/v1/attendance-extracts/$recordId/pages',
    };

/// A fresh bundle id. Random rather than derived: two sheets photographed a second
/// apart must never collide, and the id is never shown to anybody.
String newBundleId() => '${DateTime.now().microsecondsSinceEpoch}-${_rand.nextInt(1 << 32)}';

final _rand = Random();

/// Which bundle a held row belongs to. A row queued before phase 41 has no bundle key
/// and is treated as a bundle of its own, keyed by its digest — which is stable, unique
/// and already the row's identity.
String bundleIdOf(MediaIndexEntry row) {
  final context = _contextOf(row);
  return (context[kBundleKey] as String?) ?? row.sha256;
}

/// Which page of its bundle a held row is. Pre-phase-41 rows are page 1.
int pageNumberOf(MediaIndexEntry row) {
  final value = _contextOf(row)[kPageKey];
  return value is int ? value : 1;
}

/// Where this row's bundle is handed in.
String parkPathOf(MediaIndexEntry row) =>
    (_contextOf(row)[kParkPathKey] as String?) ?? kParkAttendanceSheet;

/// Which activity a photographed page was signed for — the anchor the worker
/// carried from the venue (W-MON-04-040).
///
/// Public accessors rather than another `jsonDecode` at the call site: the form
/// that offered the paper route has to be able to see that the route was taken,
/// and a second reader of this map would be a second place for the REST names
/// (`activity_row_id`, not the form's `activity_source_id`) to drift.
String? activityRowIdOf(MediaIndexEntry row) =>
    (_contextOf(row)['activity_row_id'] as String?)?.trim();

String? activityTitleOf(MediaIndexEntry row) =>
    (_contextOf(row)['activity_title'] as String?)?.trim();

Map<String, dynamic> _contextOf(MediaIndexEntry row) => row.contextJson == null
    ? const <String, dynamic>{}
    : jsonDecode(row.contextJson!) as Map<String, dynamic>;

/// Finds a media row by digest. A free function rather than a method on either
/// half, because both need it and neither should own the other.
Future<MediaIndexEntry?> mediaRowFor(AppDatabase db, String sha) =>
    (db.select(db.mediaIndexEntries)
          ..where((t) => t.sha256.equals(sha))
          ..limit(1))
        .getSingleOrNull();

/// The capture half of MON-04's paper path: a photographed sheet written to the
/// device and nothing more (M-MON04-030, FR-M-042).
///
/// **This class exists to make an invariant checkable rather than arguable.**
/// "No capture flow gained a network call" (BUILD_PLAN 5.4) held in behaviour
/// when one service owned both halves — the screen only ever called the two
/// local methods, and the sync engine was the only caller of the uploader — but
/// the screen still *held* an object that owned an `ApiClient`. Nothing reachable
/// from the screen could have used it, and that is exactly the problem with
/// proving it that way: it is a claim about today's method bodies, re-checked by
/// hand every time someone adds a method.
///
/// So the halves are separate **files**, not merely separate classes. This one
/// does not import `api_client.dart`, so the invariant is now a property of the
/// import graph: `grep` settles it, and a capture screen physically cannot reach
/// the network through the object it holds. A future method added here cannot
/// break the rule by accident, because the tool to break it is not in scope.
///
/// Deliberately **not** part of `/sync/batch`. Media does not travel in a sync
/// record (no media key in the envelope, no published document uses the `photo`
/// widget), because a photographed sheet is evidence rather than a form answer.
/// What happened to a sheet handed to [AttendanceSheetQueue.queueSheet].
///
/// A sealed result rather than an exception, because none of these is
/// exceptional: two of the three are ordinary things a worker does, and each
/// needs a different sentence on screen. Throwing would also make the budget
/// refusal look like a bug in a screen whose job is to explain it.
enum QueueOutcome {
  /// Stored and queued.
  stored,

  /// The same photograph is already held — identical bytes, so identical digest.
  /// Whatever progress it had made is kept.
  duplicate,

  /// The media budget is full (M-DATA-005). **Only new media is refused; a form
  /// is never affected**, because a form answer never comes through here.
  budgetFull,
}

class QueueResult {
  const QueueResult(this.outcome, this.sha256);

  final QueueOutcome outcome;

  /// The digest, or null when nothing was stored.
  final String? sha256;
}

/// The capture half of the paper path, for **both** kinds of sheet.
///
/// The class keeps its historical name: the queue, the vault and the
/// `media_index_entries` table it writes are already generic, and renaming the two
/// Dart classes across eleven files mid-feature would be churn in a review that is
/// about something else. What is not historical is [queueSheet]'s `parkPath` — that
/// is how a payment sheet reaches finance rather than a monitoring reviewer.
class AttendanceSheetQueue {
  AttendanceSheetQueue(this._db, this._vault, this._diag, this._budget);

  final AppDatabase _db;
  final MediaVault _vault;
  final DiagLog _diag;
  final MediaBudget _budget;

  /// Stores a photographed sheet and queues it.
  ///
  /// The session header travels in `contextJson` because the parking call needs
  /// it and the photo rides no submission payload. `activityTitle` is the
  /// server's only required field — the sheet's own printed header is
  /// deliberately not trusted.
  ///
  /// **The budget is checked here and nowhere else.** A screen that asked first
  /// and a queue that asked again could disagree, and the version that refuses
  /// has to be the one holding the bytes. The check runs *before* the vault write
  /// so a refused sheet leaves nothing behind to account for.
  ///
  /// `bundleId` and `pageNumber` are how the pages of **one** sheet find each other
  /// (phase 41): the uploader hands the whole bundle in as one record. Omit them and
  /// the photograph is a one-page sheet, which is what every caller before phase 41
  /// meant.
  Future<QueueResult> queueSheet({
    required Uint8List bytes,
    required String activityTitle,
    String? communityId,
    String? projectId,
    String? activityLocation,
    DateTime? activityStart,
    DateTime? activityEnd,
    String? activitySource,
    String? activityRowId,
    String parkPath = kParkAttendanceSheet,
    String? bundleId,
    int pageNumber = 1,
  }) async {
    // Before the vault write, not after. A refusal that has already written the
    // file would have to delete it again, and the failure mode of that is an
    // orphan on a disk the worker has just been told is full.
    //
    // A **duplicate is deliberately not budget-checked**: identical bytes overwrite
    // the same content-addressed file and so cost nothing, and refusing the second
    // photograph of a sheet already held would be a refusal with no cause. That is
    // why this check cannot simply move to the screen — only the digest says
    // whether the file is new, and only the vault knows the digest.
    if (!await _budget.canAccept(bytes.length) &&
        await mediaRowFor(_db, MediaVault.digestOf(bytes)) == null) {
      await _diag.warn(DiagEvent.mediaBudgetFull, {'bytes': bytes.length});
      return const QueueResult(QueueOutcome.budgetFull, null);
    }

    final stored = await _vault.store(bytes, kind: kMediaKindPhoto);
    final context = <String, dynamic>{
      'activity_title': activityTitle,
      if (communityId != null) 'community': communityId,
      if (projectId != null) 'project': projectId,
      if (activityLocation != null && activityLocation.isNotEmpty)
        'activity_location': activityLocation,
      if (activityStart != null) 'activity_start': _iso(activityStart),
      if (activityEnd != null) 'activity_end': _iso(activityEnd),
      // The activity anchor (W-MON-04-040, contract §7.7). The REST field names
      // are `activity_source`/`activity_row_id` — the form's own properties are
      // `activity_source_kind`/`activity_source_id`, as in REP-05 — and this is
      // where the two vocabularies meet, because this map IS the request body.
      //
      // Carried from the venue rather than asked of a reviewer weeks later: which
      // activity a page was signed for is a fact the worker holding it knows.
      if (activitySource != null && activitySource.isNotEmpty)
        'activity_source': activitySource,
      if (activityRowId != null && activityRowId.isNotEmpty)
        'activity_row_id': activityRowId,
      kParkPathKey: parkPath,
      // A page with no bundle named is a sheet of one page, which is the ordinary
      // case and needs no ceremony (phase 41).
      kBundleKey: bundleId ?? newBundleId(),
      kPageKey: pageNumber,
    };

    final existing = await mediaRowFor(_db, stored.sha256);
    if (existing != null) {
      // The same sheet photographed twice. Keep whatever progress it already
      // made rather than resetting it — the bytes are identical by definition.
      await _diag.info(DiagEvent.mediaSheetDuplicate, {'state': existing.uploadState});
      return QueueResult(QueueOutcome.duplicate, stored.sha256);
    }

    await _db.into(_db.mediaIndexEntries).insert(
          MediaIndexEntriesCompanion.insert(
            sha256: stored.sha256,
            path: stored.path,
            kind: stored.kind,
            uploadState: MediaUploadState.pending,
            bytes: stored.bytes,
            createdAt: DateTime.now(),
            contextJson: Value(jsonEncode(context)),
          ),
        );
    await _diag.info(DiagEvent.mediaSheetQueued, {'bytes': stored.bytes});
    return QueueResult(QueueOutcome.stored, stored.sha256);
  }

  /// How many sheets are still on their way — what the screen shows.
  Future<List<MediaIndexEntry>> pendingSheets() async {
    final rows = await _db.select(_db.mediaIndexEntries).get();
    return [
      for (final row in rows)
        if (row.kind == kMediaKindPhoto &&
            row.uploadState != MediaUploadState.parked)
          row,
    ];
  }

  Future<List<MediaIndexEntry>> allSheets() async {
    final rows = await _db.select(_db.mediaIndexEntries).get();
    return [for (final row in rows) if (row.kind == kMediaKindPhoto) row];
  }

  /// Every page currently held for one bundle, in page order.
  ///
  /// Ordered by the stored page number rather than by insertion, because a worker may
  /// reorder pages before the bundle is handed in — the paper's own corner numbers are
  /// not reliable (the Dambam bundle's sixteenth sheet is written "9"), so the order
  /// the worker confirms is the order that counts.
  Future<List<MediaIndexEntry>> pagesOfBundle(String bundleId) async {
    final rows = await allSheets();
    final mine = [
      for (final row in rows)
        if (bundleIdOf(row) == bundleId) row,
    ];
    mine.sort((a, b) => pageNumberOf(a).compareTo(pageNumberOf(b)));
    return mine;
  }

  /// Rewrite a bundle's page order from a list of digests.
  ///
  /// Refused once any page of the bundle has been handed in: renumbering then would
  /// disagree with the pages the server already holds, and the server's own numbering
  /// is what the reviewer's page rail counts.
  Future<bool> reorderBundle(String bundleId, List<String> orderedShas) async {
    final rows = await pagesOfBundle(bundleId);
    if (rows.any((row) => row.uploadState == MediaUploadState.parked)) return false;
    final held = {for (final row in rows) row.sha256: row};
    for (var index = 0; index < orderedShas.length; index++) {
      final row = held[orderedShas[index]];
      if (row == null) continue;
      final context = row.contextJson == null
          ? <String, dynamic>{}
          : jsonDecode(row.contextJson!) as Map<String, dynamic>;
      context[kPageKey] = index + 1;
      await (_db.update(_db.mediaIndexEntries)..where((t) => t.sha256.equals(row.sha256)))
          .write(MediaIndexEntriesCompanion(contextJson: Value(jsonEncode(context))));
    }
    return true;
  }

  /// Puts a stranded sheet back in the queue — what "Send again" does.
  ///
  /// `needsAttention` was a **dead end**: [AttendanceSheetUploader.drain] skips
  /// those rows, and nothing else wrote one back to `pending`. Six failures is
  /// under an hour of a bad link on the retry ladder (15s, 1m, 4m, 16m, 30m), so
  /// an afternoon out of coverage could strand a sheet for good — and the one
  /// thing a worker would try, re-picking the same photograph, lands in
  /// [queueSheet]'s duplicate branch, which deliberately keeps the row's state
  /// and so keeps it dead.
  ///
  /// **A revived page starts its upload again, and that is a real cost worth
  /// naming.** Marking a row exhausted overwrites the state that recorded how far
  /// it had got, so there is nothing left to resume from — and a presigned url is
  /// never persisted (it expires in ≤15 minutes), so even a page whose bytes
  /// reached storage must ask for a fresh slot before it can prove it. The
  /// expensive case is a bundle exhausted at step 4: its pages were `confirmed`,
  /// and reviving sends all sixteen Dambam photographs up a second time. Fixing
  /// that means recording exhaustion beside the progress state rather than on top
  /// of it, which is a wider change than "the button should work" — so it is a
  /// known cost here, not a hidden one.
  ///
  /// `serverMediaId` and `parkedRecordId` are still kept. `_putBytes` clears the
  /// media id itself when its url has gone stale, so holding it costs nothing;
  /// and a row that lost `parkedRecordId` would be handed in twice, because step 4
  /// creates a record every time it succeeds.
  ///
  /// Rows already `parked` are left alone. They are done, and "send again" on a
  /// delivered sheet would mean a second record.
  Future<int> retryBundle(String bundleId) async {
    final pages = await pagesOfBundle(bundleId);
    var revived = 0;
    for (final row in pages) {
      if (row.uploadState == MediaUploadState.parked) continue;
      await (_db.update(_db.mediaIndexEntries)
            ..where((t) => t.sha256.equals(row.sha256)))
          .write(MediaIndexEntriesCompanion(
        uploadState: Value(row.uploadState == MediaUploadState.needsAttention
            ? MediaUploadState.pending
            : row.uploadState),
        // Both cleared, and that is the revival: the count is what exhausted the
        // ladder and the timestamp is what defers the next attempt.
        attemptCount: const Value(0),
        nextAttemptAt: const Value(null),
        lastError: const Value(null),
      ));
      revived++;
    }
    if (revived > 0) {
      await _diag.info(DiagEvent.mediaSheetQueued, {'revived': revived});
    }
    return revived;
  }

  /// Removes a sheet the worker has given up on — "Discard" on the photographs
  /// screen. Returns how many pages went.
  ///
  /// Added for a sheet the server will **never** take: one filed as coming from a
  /// plan with no plan row picked (2026-09-23). The anchor is frozen into the
  /// page's context, so "Send now" asks the same refused question again, and
  /// before this the card could only sit there. Discarding it and photographing
  /// the paper again from a form with the row picked is the way out.
  ///
  /// **Only pages not yet handed in.** A `parked` page is on the server already;
  /// deleting its row here would not take it back, and it would make a page
  /// appended later look like the first page of a new sheet. Those rows stay, and
  /// a bundle that is all parked discards nothing.
  ///
  /// The row goes first and the file second: a row pointing at a missing file is
  /// a state the screen already handles ("no longer on this phone"), whereas a file
  /// with no row is an orphan the storage budget counts and nothing can remove.
  /// Bytes already uploaded stay in storage as an unreferenced object — the server
  /// has no delete for media, and one unreferenced photograph is harmless.
  Future<int> discardBundle(String bundleId) async {
    final pages = await pagesOfBundle(bundleId);
    var discarded = 0;
    for (final row in pages) {
      if (row.uploadState == MediaUploadState.parked) continue;
      await (_db.delete(_db.mediaIndexEntries)..where((t) => t.sha256.equals(row.sha256))).go();
      await _vault.delete(row.path);
      discarded++;
    }
    if (discarded > 0) {
      await _diag.info(DiagEvent.mediaSheetDiscarded, {'pages': discarded});
    }
    return discarded;
  }

  /// Every stranded sheet at once — the catch-all on the Storage screen, for a
  /// worker who sees the "could not be sent" count without remembering which
  /// capture it belongs to.
  Future<int> retryAllStranded() async {
    final rows = await allSheets();
    final stranded = {
      for (final row in rows)
        if (row.uploadState == MediaUploadState.needsAttention) bundleIdOf(row),
    };
    var revived = 0;
    for (final bundleId in stranded) {
      revived += await retryBundle(bundleId);
    }
    return revived;
  }

  /// Every sheet still on the phone, back to the front of the queue — what "Send all
  /// now" on the photographs screen does.
  ///
  /// Wider than [retryAllStranded] on purpose. That one revives only the exhausted,
  /// because the Storage screen's figure names those and nothing else. A worker on the
  /// photographs screen is looking at a sheet that is merely *waiting* — deferred up
  /// to thirty minutes down the ladder after a bad patch of signal — and "send now"
  /// has to mean now, not "when the ladder says". [retryBundle] already clears the
  /// deferral along with the count, so this is that same revival applied to every
  /// bundle that has not been handed in.
  Future<int> retryAllHeld() async {
    final rows = await pendingSheets();
    final held = {for (final row in rows) bundleIdOf(row)};
    var revived = 0;
    for (final bundleId in held) {
      revived += await retryBundle(bundleId);
    }
    return revived;
  }

  static String _iso(DateTime value) =>
      '${value.year.toString().padLeft(4, '0')}-'
      '${value.month.toString().padLeft(2, '0')}-'
      '${value.day.toString().padLeft(2, '0')}';
}
