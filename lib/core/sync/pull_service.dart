import 'dart:convert';

import 'package:drift/drift.dart';

import '../../features/communities/data/community_repository.dart';
import '../../features/settings/data/org_profile_repository.dart';
import '../constants/submission_state.dart';
import '../data/project_repository.dart';
import '../db/app_database.dart';
import '../diagnostics/diag_log.dart';
import '../media/media_vault.dart';
import '../network/api_client.dart';
import '../network/api_exception.dart';
import 'sync_keys.dart';

/// What one pull run brought down.
class PullReport {
  const PullReport({
    this.schemas = 0,
    this.referenceItems = 0,
    this.tombstones = 0,
    this.weightSets = 0,
    this.outcomes = 0,
    this.projects = 0,
    this.communities = 0,
    this.orgProfile = 0,
    this.wipeRequested = false,
  });

  final int schemas;
  final int referenceItems;
  final int tombstones;
  final int weightSets;
  final int outcomes;
  final int projects;
  final int communities;

  /// 1 when the organisation's MOB-03 profile was refreshed. Deliberately **not**
  /// in [total]: that figure drives "n items received" in the UI, and a cache of
  /// the org's own letterhead is not an item a worker received.
  final int orgProfile;

  /// The server asked this device to destroy itself (M-SYS-003). Acted on by
  /// `WipeService`, not here — a pull must not delete the database it is
  /// halfway through writing.
  final bool wipeRequested;

  int get total => schemas + referenceItems + outcomes + communities;

  PullReport plus(PullReport other) => PullReport(
        schemas: schemas + other.schemas,
        referenceItems: referenceItems + other.referenceItems,
        tombstones: tombstones + other.tombstones,
        weightSets: weightSets + other.weightSets,
        outcomes: outcomes + other.outcomes,
        projects: projects + other.projects,
        communities: communities + other.communities,
        orgProfile: orgProfile + other.orgProfile,
        wipeRequested: wipeRequested || other.wipeRequested,
      );
}

/// The pull half of the sync engine (BUILD_PLAN 5.3, M-DATA-002, FR-M-020).
///
/// Three independent cursored streams, each with its own cursor row. The
/// discipline that makes an interrupted pull safe is simple and absolute: **a
/// cursor is written in the same transaction as the data it describes.** Save
/// the cursor first and a killed process silently skips a page of reference
/// data forever — a picker that is quietly missing three wards, which nobody
/// will diagnose in the field. Save it last, outside the transaction, and the
/// same kill re-applies a page, which is merely wasteful. So: same transaction,
/// every time.
///
/// Three non-cursored endpoints ride along because the streams do not carry them:
/// the assigned-project list, per-project communities (project-scoped captured
/// data, deliberately outside the reference stream — see the Phase 4 contract
/// note in BUILD_PLAN), and the deploying organisation's own MOB-03 profile
/// (11.5, D17 — the requirement names the reference stream and is wrong).
class PullService {
  PullService(this._api, this._db, this._communities, this._diag,
      {OrgProfileRepository? orgProfile, MediaVault? vault})
      : _orgProfileOrNull = orgProfile,
        _vaultOrNull = vault;

  final ApiClient _api;
  final AppDatabase _db;
  final CommunityRepository _communities;
  final DiagLog _diag;

  /// Built here rather than injected so every existing four-argument
  /// construction keeps compiling. It holds no state of its own — the assigned
  /// set lives in the database — so a second instance elsewhere is harmless.
  late final ProjectRepository _projects = ProjectRepository(_db, _diag);

  /// Optional so the many existing tests that build a `PullService` with four
  /// positional arguments keep compiling, and so a test that does not care about
  /// the org profile does not have to wire a vault. A pull without them simply
  /// skips that step — the same seam `sheets` and `budget` use on the engine.
  final OrgProfileRepository? _orgProfileOrNull;
  final MediaVault? _vaultOrNull;

  /// Safety valve on the schema stream's paging loop. A server that keeps
  /// handing back a fresh cursor with items forever must not spin a handset
  /// flat; whatever is left arrives on the next run.
  static const maxSchemaPages = 50;

  /// [drainInbox] keeps asking the inbox for pages until it goes quiet, instead
  /// of taking one per run. Reserved for the explicit "get everything again"
  /// path: an ordinary run would pay one extra round trip every time to learn
  /// what it already believes, which is not free on a 2G handset.
  Future<PullReport> pullAll({bool drainInbox = false}) async {
    var report = const PullReport();
    report = report.plus(PullReport(schemas: await pullSchemas()));
    report = report.plus(await pullReference());
    report = report.plus(await pullSettlements());
    report = report.plus(await pullProjects());
    report = report.plus(await pullCommunities());
    report = report.plus(await pullInbox(drain: drainInbox));
    // After both, so it can resolve rows the inbox delivered this run against
    // communities delivered this run — in either order.
    await _stampUnresolvedRows();
    report = report.plus(await pullOrgProfile());
    await _db.kvPut(SyncKeys.lastPullAt, DateTime.now().toIso8601String());
    await _db.kvPut(SyncKeys.lastPulledCount, '${report.total}');
    return report;
  }

  // ----------------------------------------------------------------- cursors --

  Future<String?> cursorFor(PullStream stream) async {
    final row = await (_db.select(_db.syncCursors)
          ..where((t) => t.stream.equals(stream.name)))
        .getSingleOrNull();
    return row?.cursor;
  }

  /// The streams a worker may ask for again from the beginning.
  ///
  /// All three, and `inbox` was added on the strength of a correction. It was
  /// excluded on the grounds that "re-reading it from a null cursor invites the
  /// server to re-send a wipe this device already carried out". **That is not how
  /// the wipe works.** `wipe` is `bool(device.wipe_requested)` — a live flag on
  /// the Device row, sent on *every* inbox pull whatever the cursor says, and
  /// never cleared server-side. A null cursor changes nothing about it, so the
  /// exclusion bought no wipe safety at all, while costing the only way to ask
  /// for the MON-01 activity list or the DIP schedule again. "Get forms and lists
  /// again" could refresh neither, which is exactly what a worker presses it for.
  ///
  /// Each member is safe to replay, for a different reason:
  ///
  ///  * **schemas** — `insertAllOnConflictUpdate` keyed by code+version.
  ///  * **reference** — a pull with no cursor is a wholesale replace that
  ///    deliberately preserves settlements added in the field.
  ///  * **settlements** — a pull with no cursor comes back `reset: true`, and
  ///    that replace preserves field-added settlements the same way.
  ///  * **inbox** — every slot upserts. A review outcome re-applies state the
  ///    record already carries; the DIP schedule and the tracker rows are keyed
  ///    upserts, and [_applyTrackerRows] carries `pendingDeltaJson` and
  ///    `pendingSubmissionId` across explicitly, so a replay cannot discard a
  ///    worker's unsent row edit. That last property is the one this rests on,
  ///    and `pull_service_test.dart` pins it.
  static const refreshableStreams = {
    PullStream.schemas,
    PullStream.reference,
    PullStream.settlements,
    PullStream.inbox,
  };

  /// Forgets the cursors for [refreshableStreams], so the next pull asks for
  /// everything in scope rather than the delta since last time (M-DATA-002).
  ///
  /// For the case ordinary syncing cannot reach: the server changed data without
  /// advancing the high-water mark the cursor is compared against — rows
  /// corrected in place, a backend cursor reset, a mirror left partial by a
  /// device that was wiped mid-page. Ordinary edits need none of this; they
  /// arrive on the next run.
  ///
  /// Deletes rather than nulls the row: `cursorFor` reads a missing row as "no
  /// cursor", which is exactly first-contact behaviour, and a row with a null
  /// cursor and a stale `updatedAt` would make the freshness line in
  /// [SyncDetailsSheet] claim data arrived when it did not.
  Future<void> forgetRefreshableCursors() async {
    await (_db.delete(_db.syncCursors)
          ..where((t) =>
              t.stream.isIn(refreshableStreams.map((s) => s.name).toList())))
        .go();
    await _diag.info(DiagEvent.pullStreamApplied, {
      'stream': 'cursors_forgotten',
      'items': refreshableStreams.length,
    });
  }

  Future<void> _saveCursor(PullStream stream, String cursor) =>
      _db.into(_db.syncCursors).insertOnConflictUpdate(SyncCursorsCompanion(
            stream: Value(stream.name),
            cursor: Value(cursor),
            updatedAt: Value(DateTime.now()),
          ));

  Future<Map<String, dynamic>> _get(String path,
      {Map<String, dynamic>? query}) async {
    final envelope = await _api.getEnvelope(path, query: query);
    return (envelope.data as Map<String, dynamic>?) ?? const {};
  }

  // ----------------------------------------------------------------- schemas --

  /// Pages `/sync/schemas` until a page comes back empty. The highest version
  /// per code wins at read time; older versions are kept on purpose, because
  /// a submission captured against v1 stays bound to v1 forever (P-QA-5).
  Future<int> pullSchemas() async {
    var cursor = await cursorFor(PullStream.schemas);
    var applied = 0;
    for (var page = 0; page < maxSchemaPages; page++) {
      final data = await _get(PullStream.schemas.path,
          query: {if (cursor != null) 'cursor': cursor});
      final items = (data['items'] as List? ?? const [])
          .cast<Map<String, dynamic>>();
      final next = data['next_cursor'] as String?;
      if (items.isEmpty) break;

      await _db.transaction(() async {
        await _db.batch((b) => b.insertAllOnConflictUpdate(
              _db.formSchemas,
              [
                for (final s in items)
                  FormSchemasCompanion.insert(
                    code: s['code'] as String,
                    version: s['version'] as int,
                    schemaJson: jsonEncode(s['document']),
                    receivedAt: DateTime.now(),
                  ),
              ],
            ));
        if (next != null) await _saveCursor(PullStream.schemas, next);
      });
      applied += items.length;
      if (next == null || next == cursor) break;
      cursor = next;
    }
    if (applied > 0) {
      await _diag.info(DiagEvent.pullStreamApplied,
          {'stream': PullStream.schemas.name, 'items': applied});
    }
    return applied;
  }

  // --------------------------------------------------------------- reference --

  /// `/sync/reference` is snapshot-shaped, not delta-shaped: when anything in
  /// scope changed the server re-sends everything in scope, and when nothing
  /// changed it sends empty lists. Reference data moves rarely enough (P-QA-5)
  /// that a full re-send is the cheaper design, and it means the mirrors can be
  /// replaced wholesale instead of reconciled row by row.
  ///
  /// Two things survive the replace: settlements the worker added in the field
  /// (they have no server identity yet), and — via `insertAllOnConflictUpdate`
  /// — option-item rows the seed installed before first contact.
  Future<PullReport> pullReference() async {
    final cursor = await cursorFor(PullStream.reference);
    final data = await _get(PullStream.reference.path, query: {
      if (cursor != null) 'cursor': cursor,
      // Settlements come from their own paged stream ([pullSettlements]). A
      // server older than contract §7.19 ignores this and still sends them
      // inline, which the `settlement` branch below goes on applying.
      'settlements': 'paged',
    });
    final items =
        (data['items'] as List? ?? const []).cast<Map<String, dynamic>>();
    final tombstones =
        (data['tombstones'] as List? ?? const []).cast<Map<String, dynamic>>();
    final weightSets = (data['scoring_weights'] as List? ?? const [])
        .cast<Map<String, dynamic>>();
    final next = data['next_cursor'] as String?;

    // Assignments are applied **before** the early return below, and that
    // placement is the whole reason this is not folded into the transaction
    // further down.
    //
    // `projects` is sent whole on every pull, but the early return fires
    // whenever the geo snapshot is unchanged — which is the normal steady
    // state for a device that has been in the field a week. Handle it after
    // that return and the assigned set updates only on the rare pull that also
    // carried reference deltas: it would freeze at whatever it was on first
    // run, and nothing anywhere would say so.
    //
    // `containsKey`, never `as List? ?? const []`. The idiom used for `items`
    // three lines up collapses absent and empty into the same value, and here
    // that collapse is a fleet-wide outage: an older backend sends no
    // `projects` key at all, so every handset on the next sync would read
    // "assigned to nothing" and stop offering any project. Absent means we
    // were not told. Empty means we were told none. `_get` already returns
    // `{}` for a null or non-map body, so a malformed response also reads as
    // absent, which is the safe direction.
    final projectsCount = await _applyAssignedProjects(data);

    if (items.isEmpty && tombstones.isEmpty && weightSets.isEmpty) {
      // Already current. Advance the cursor anyway — the server moved its
      // high-water mark and repeating this page next time buys nothing.
      if (next != null && next != cursor) {
        await _saveCursor(PullStream.reference, next);
      }
      return PullReport(projects: projectsCount);
    }

    final byKind = <String, List<Map<String, dynamic>>>{};
    for (final item in items) {
      byKind.putIfAbsent(item['kind'] as String, () => []).add(item);
    }
    // Geo parents arrive as server ids; the mirrors are keyed by code, so each
    // child's parent id is resolved against the same snapshot — through an
    // index. This was a linear scan per child, which is quadratic: 300k inline
    // settlements against 4.8k wards is ~1.4 billion comparisons on a phone.
    final codeById = <String, Map<String, String>>{};
    String? codeOf(String kind, dynamic id) {
      if (id == null) return null;
      final index = codeById.putIfAbsent(kind, () => {
            for (final item in byKind[kind] ?? const <Map<String, dynamic>>[])
              if (item['id'] != null && item['code'] is String)
                item['id'].toString(): item['code'] as String,
          });
      return index[id.toString()];
    }

    await _db.transaction(() async {
      if (byKind.containsKey('state')) {
        await _db.delete(_db.refStates).go();
        await _db.batch((b) => b.insertAll(_db.refStates, [
              for (final s in byKind['state']!)
                RefStatesCompanion.insert(
                  id: Value(s['id']?.toString()),
                  code: s['code'] as String,
                  name: s['name_en'] as String,
                  nameHa: Value(s['name_ha'] as String?),
                ),
            ]));
      }
      if (byKind.containsKey('lga')) {
        await _db.delete(_db.refLgas).go();
        await _db.batch((b) => b.insertAll(_db.refLgas, [
              for (final l in byKind['lga']!)
                RefLgasCompanion.insert(
                  id: Value(l['id']?.toString()),
                  code: l['code'] as String,
                  stateCode: codeOf('state', l['state']) ?? '',
                  name: l['name_en'] as String,
                  nameHa: Value(l['name_ha'] as String?),
                ),
            ]));
      }
      if (byKind.containsKey('ward')) {
        await _db.delete(_db.refWards).go();
        await _db.batch((b) => b.insertAll(_db.refWards, [
              for (final w in byKind['ward']!)
                RefWardsCompanion.insert(
                  id: Value(w['id']?.toString()),
                  code: w['code'] as String,
                  lgaCode: codeOf('lga', w['lga']) ?? '',
                  name: w['name_en'] as String,
                  nameHa: Value(w['name_ha'] as String?),
                ),
            ]));
      }
      if (byKind.containsKey('settlement')) {
        await (_db.delete(_db.refSettlements)
              ..where((t) => t.isLocalAddition.equals(false)))
            .go();
        await _db.batch((b) => b.insertAllOnConflictUpdate(
              _db.refSettlements,
              [
                for (final s in byKind['settlement']!)
                  RefSettlementsCompanion.insert(
                    id: Value(s['id']?.toString()),
                    code: s['code'] as String,
                    wardCode: codeOf('ward', s['ward']) ?? '',
                    name: s['name_en'] as String,
                    nameHa: Value(s['name_ha'] as String?),
                  ),
              ],
            ));
      }
      if (byKind.containsKey('option_list')) {
        for (final list in byKind['option_list']!) {
          final listCode = list['code'] as String;
          final allowsOther = list['allows_other_text'] as bool? ?? false;
          await _db.batch((b) => b.insertAllOnConflictUpdate(
                _db.optionItems,
                [
                  for (final item in (list['items'] as List)
                      .cast<Map<String, dynamic>>())
                    OptionItemsCompanion.insert(
                      listCode: listCode,
                      optionCode: item['code'] as String,
                      labelEn: item['label_en'] as String,
                      labelHa: Value(item['label_ha'] as String?),
                      sortOrder: Value(item['sort_order'] as int? ?? 0),
                      allowsOtherText: Value(allowsOther),
                      active: Value(item['active'] as bool? ?? true),
                    ),
                ],
              ));
        }
      }

      await _applyTombstones(tombstones);
      await _applyWeightSets(weightSets);

      if (next != null) await _saveCursor(PullStream.reference, next);
    });

    await _diag.info(DiagEvent.pullStreamApplied, {
      'stream': PullStream.reference.name,
      'items': items.length,
      'tombstones': tombstones.length,
    });

    return PullReport(
      referenceItems: items.length,
      tombstones: tombstones.length,
      weightSets: weightSets.length,
      projects: projectsCount,
    );
  }

  /// Rows per `/sync/settlements` page. ~250 bytes each as JSON, so about half
  /// a megabyte: one bearable round trip on 2G, one short SQLite transaction.
  static const settlementPageSize = 2000;

  /// Safety valve on the settlement paging loop — 1M rows at the page size,
  /// several times the whole national list. Whatever is left (a server handing
  /// back fresh cursors forever) arrives on the next run.
  static const maxSettlementPages = 500;

  /// `/sync/settlements` (contract §7.19) — the settlements in this worker's
  /// scope, drained page by page.
  ///
  /// Each page is applied in the **same transaction** that saves its cursor, as
  /// on every other stream: a killed process re-applies a page at worst, never
  /// skips one. A page marked `reset` (first contact, or the server saw the
  /// worker's scope change) clears the server's rows first. Settlements added in
  /// the field are kept through that, as the reference snapshot always has.
  ///
  /// A server that predates §7.19 answers 404; it delivered settlements inline
  /// on the reference stream already, so there is nothing to do.
  Future<PullReport> pullSettlements() async {
    var cursor = await cursorFor(PullStream.settlements);
    // Wards are applied by [pullReference] before this runs, and the mirror is
    // keyed by code while a settlement names its ward by server id.
    final wardCodeById = {
      for (final w in await _db.select(_db.refWards).get())
        if (w.id != null) w.id!: w.code,
    };
    var applied = 0;
    var dropped = 0;
    for (var page = 0; page < maxSettlementPages; page++) {
      final Map<String, dynamic> data;
      try {
        data = await _get(PullStream.settlements.path, query: {
          if (cursor != null) 'cursor': cursor,
          'limit': '$settlementPageSize',
        });
      } on ApiException catch (e) {
        if (e.statusCode == 404) return PullReport(referenceItems: applied);
        rethrow;
      }
      final items =
          (data['items'] as List? ?? const []).cast<Map<String, dynamic>>();
      final tombstones = (data['tombstones'] as List? ?? const [])
          .cast<Map<String, dynamic>>();
      final next = data['next_cursor'] as String?;
      final reset = data['reset'] == true;

      await _db.transaction(() async {
        if (reset) {
          await (_db.delete(_db.refSettlements)
                ..where((t) => t.isLocalAddition.equals(false)))
              .go();
        }
        if (items.isNotEmpty) {
          await _db.batch((b) => b.insertAllOnConflictUpdate(
                _db.refSettlements,
                [
                  for (final s in items)
                    RefSettlementsCompanion.insert(
                      id: Value(s['id']?.toString()),
                      code: s['code'] as String,
                      wardCode: wardCodeById[s['ward']?.toString()] ?? '',
                      name: s['name_en'] as String,
                      nameHa: Value(s['name_ha'] as String?),
                    ),
                ],
              ));
        }
        final goneIds = [
          for (final t in tombstones)
            if (t['id'] != null) t['id'].toString(),
        ];
        if (goneIds.isNotEmpty) {
          await (_db.delete(_db.refSettlements)
                ..where((t) => t.id.isIn(goneIds)))
              .go();
        }
        if (next != null) await _saveCursor(PullStream.settlements, next);
      });
      applied += items.length;
      dropped += tombstones.length;

      if (data['complete'] == true || next == null || next == cursor) break;
      cursor = next;
    }
    await _diag.info(DiagEvent.pullStreamApplied, {
      'stream': PullStream.settlements.name,
      'items': applied,
      'tombstones': dropped,
    });
    return PullReport(referenceItems: applied, tombstones: dropped);
  }

  /// Adopts the `projects` key from a `/sync/reference` page, if it is there.
  ///
  /// Returns the number of assigned projects, or 0 when the key was absent —
  /// the two are distinguishable by [SyncKeys.assignedProjectsSource], never by
  /// this count, because "assigned to nothing" also counts 0.
  ///
  /// Pruning is deliberately asymmetric and the asymmetry is not an oversight:
  ///
  /// * **Communities are pruned.** They are re-fetched in full on every
  ///   `pullAll` (paged, but every page, every time), so a row deleted here
  ///   comes back the moment the assignment does.
  /// * **DIP days and tracker rows are not, and must not be.** They arrive on
  ///   the inbox stream, `inbox` is deliberately absent from
  ///   [refreshableStreams], and the server sends deltas keyed on `updated_at`.
  ///   Delete a day here and re-assigning the worker tomorrow will not bring it
  ///   back — the plan's `updated_at` does not move, so it is never re-sent, and
  ///   `forgetRefreshableCursors` cannot reach it either. That is irreversible
  ///   loss with no repair path anywhere in the app. Those two tables are scoped
  ///   where they are *read* instead, which costs nothing and undoes itself.
  ///
  /// Rows this device captured (`serverId == null`) are never pruned whatever
  /// the assignment says. They are the worker's own work and may not even have
  /// been sent yet.
  Future<int> _applyAssignedProjects(Map<String, dynamic> data) async {
    if (!data.containsKey('projects')) return 0;
    final raw = data['projects'];
    if (raw is! List) return 0;

    await _projects.applyAssigned(raw);
    final scope = await _projects.scope();

    var pruned = 0;
    if (scope.isKnown && !scope.isEmpty) {
      pruned = await (_db.delete(_db.communities)
            ..where((t) =>
                t.projectId.isNotIn(scope.ids) & t.serverId.isNotNull()))
          .go();
    }

    await _diag.info(DiagEvent.assignedProjectsApplied, {
      'assigned': scope.ids.length,
      'communities_pruned': pruned,
    });
    return scope.ids.length;
  }

  /// Deactivated entries the device must drop. Mostly redundant — the snapshot
  /// replace above already omits them — but a tombstone for a kind whose
  /// snapshot was empty this round is the one case the replace cannot cover.
  /// Keyed by server id, which is why the mirrors carry one.
  Future<void> _applyTombstones(List<Map<String, dynamic>> tombstones) async {
    for (final stone in tombstones) {
      final id = stone['id']?.toString();
      if (id == null) continue;
      switch (stone['kind']) {
        case 'state':
          await (_db.delete(_db.refStates)..where((t) => t.id.equals(id))).go();
        case 'lga':
          await (_db.delete(_db.refLgas)..where((t) => t.id.equals(id))).go();
        case 'ward':
          await (_db.delete(_db.refWards)..where((t) => t.id.equals(id))).go();
        case 'settlement':
          // A field-added settlement has no server id, so it can never match
          // a tombstone — local additions are safe here by construction.
          await (_db.delete(_db.refSettlements)..where((t) => t.id.equals(id)))
              .go();
      }
    }
  }

  /// Versioned MOB-09 weight-sets (sync-contract §5 reserved slot, now
  /// populated). Cached here so Phase 7's scoring has them offline; the whole
  /// server object is kept because the deficit constants travel beside the
  /// weights and the parity contract is about both.
  Future<void> _applyWeightSets(List<Map<String, dynamic>> weightSets) async {
    if (weightSets.isEmpty) return;
    await _db.batch((b) => b.insertAllOnConflictUpdate(
          _db.scoringWeights,
          [
            for (final set in weightSets)
              if (set['version'] is int)
                ScoringWeightsCompanion.insert(
                  // A lone INTEGER PRIMARY KEY is a rowid alias, so drift
                  // makes it optional; the server's version is authoritative.
                  version: Value(set['version'] as int),
                  weightsJson: jsonEncode(set),
                  receivedAt: DateTime.now(),
                ),
          ],
        ));
  }

  // ------------------------------------------------------------------- inbox --

  /// `/sync/inbox` — what the server has to say about work this device sent
  /// (review outcomes), the remote-wipe instruction, and the two read-only
  /// mirrors it keeps for us: MOB-13's DIP days and MON-01's tracker rows.
  ///
  /// Outcomes are matched on `client_uuid` first. The device minted that id, so
  /// it is the only join key guaranteed to exist for a record whose `server_id`
  /// never made it back (a push whose response was lost). `server_id` is the
  /// fallback, and is filled in when the match succeeds.
  ///
  /// All four slots share **one cursor**, so all four must be applied in the
  /// same transaction that advances it — a commit that saved the cursor without
  /// the rows would lose them permanently, since the server only sends deltas.
  /// One page per run by default; [drain] keeps asking until the stream is quiet.
  ///
  /// The server caps a page at 500 outcomes, 50 DIP plans and 100 trackers, so a
  /// device coming back from a long spell offline — or one just told to forget
  /// this cursor — needs as many runs as it has pages. That is invisible while a
  /// device is keeping up, and wrong the moment somebody presses "Get forms and
  /// lists again" and watches a single page arrive under a message promising
  /// everything.
  ///
  /// Draining is not the default because the only honest terminator is an empty
  /// page: the shared cursor is pinned to whichever slot truncated, so a moved
  /// cursor cannot tell "that was the last page" from "there is more". Every
  /// ordinary run would therefore pay one extra round trip to be told what it
  /// already believed.
  Future<PullReport> pullInbox({bool drain = false}) async {
    var cursor = await cursorFor(PullStream.inbox);
    var applied = 0;
    var days = 0;
    var plans = 0;
    var rows = 0;
    var wipe = false;

    for (var page = 0; page < maxSchemaPages; page++) {
      final data = await _get(PullStream.inbox.path,
          query: {if (cursor != null) 'cursor': cursor});
      final outcomes =
          (data['outcomes'] as List? ?? const []).cast<Map<String, dynamic>>();
      final schedule = (data['dip_schedule'] as List? ?? const [])
          .cast<Map<String, dynamic>>();
      // DIP headers, every status — the MOB-13 day plan's pick list (§7.15).
      // Its own key, its own table; never folded into the schedule.
      final planHeaders = (data['dip_plans'] as List? ?? const [])
          .cast<Map<String, dynamic>>();
      final trackerRows = (data['tracker_rows'] as List? ?? const [])
          .cast<Map<String, dynamic>>();
      // MON-03's rows ride their own slot. Never appended to `tracker_rows`: this
      // build could tell them apart, but a *shipped* one could not, and the server
      // has to be safe for both (contract §7.11).
      final transitionRows = (data['transition_rows'] as List? ?? const [])
          .cast<Map<String, dynamic>>();
      final pageWipe = data['wipe'] == true;
      final next = data['next_cursor'] as String?;
      wipe = wipe || pageWipe;

      // A page carrying only headers is not a quiet stream (§7.15, as §7.11).
      final empty = outcomes.isEmpty &&
          schedule.isEmpty &&
          planHeaders.isEmpty &&
          trackerRows.isEmpty &&
          transitionRows.isEmpty;

      final startedAt = cursor;
      await _db.transaction(() async {
        for (final outcome in outcomes) {
          if (await _applyOutcome(outcome)) applied++;
        }
        days += await _applySchedule(schedule);
        plans += await _applyPlanHeaders(planHeaders);
        rows += await _applyTrackerRows(trackerRows, kind: 'implementation');
        rows += await _applyTrackerRows(transitionRows, kind: 'transition');
        if (pageWipe) {
          // Recorded durably, acted on outside this transaction: a kill between
          // the two still wipes, because boot reads this flag (M-SYS-003).
          await _db.kvPut(SyncKeys.wipePending, '1');
        }
        if (next != null && next != startedAt) {
          await _saveCursor(PullStream.inbox, next);
        }
      });

      // Stop on an empty page or a cursor that did not move — and always after
      // the first page unless the caller asked to drain.
      if (!drain || empty || next == null || next == startedAt) break;
      cursor = next;
    }

    if (applied > 0) {
      await _diag.info(
          DiagEvent.inboxOutcomeApplied, {'outcomes': applied});
    }
    if (days > 0 || rows > 0 || plans > 0) {
      await _diag.info(DiagEvent.pullStreamApplied, {
        'stream': 'dip_schedule',
        'days': days,
        'tracker_rows': rows,
        'dip_plans': plans,
      });
    }
    if (wipe) await _diag.warn(DiagEvent.wipeInstructionReceived);

    return PullReport(outcomes: applied, wipeRequested: wipe);
  }

  /// MOB-13 (M-MOB13-010): the inbox sends one item per **plan**, and a worker
  /// looks at a **day**, so the plan is flattened into its days here.
  ///
  /// Upsert, never replace-all: this is a delta stream keyed on the plan's
  /// `updated_at`, so a pull that mentions one plan says nothing about the
  /// others. Days removed from a re-planned day list are dropped, though —
  /// scoped to that plan only, because a day that no longer exists must not
  /// keep showing up in tomorrow's schedule.
  Future<int> _applySchedule(List<Map<String, dynamic>> plans) async {
    var written = 0;
    for (final plan in plans) {
      final planId = plan['id'] as String?;
      final days =
          (plan['days'] as List? ?? const []).cast<Map<String, dynamic>>();
      if (planId == null) continue;

      final keep = <String>[];
      for (final day in days) {
        final id = day['id'] as String?;
        final date = _date(day['day_date']);
        // A day with no id cannot be referenced by a tally (Phase 10) and a day
        // with no date cannot be placed in a schedule. Either way there is
        // nothing honest to show, so it is skipped rather than guessed at.
        if (id == null || date == null) continue;
        keep.add(id);
        // A worker's unsent outcome survives the pull, as a tracker row's unsent
        // delta does: the server's copy is the base the edit was made against.
        final existing = await (_db.select(_db.dipDays)
              ..where((t) => t.id.equals(id))
              ..limit(1))
            .getSingleOrNull();
        await _db.into(_db.dipDays).insertOnConflictUpdate(
              DipDaysCompanion.insert(
                id: id,
                pendingOutcomeJson: Value(existing?.pendingOutcomeJson),
                pendingSubmissionId: Value(existing?.pendingSubmissionId),
                teamId: (plan['team_code'] as String?) ?? '',
                dayDate: date,
                settlement: (day['settlement_name'] as String?) ?? '',
                transport: Value(day['transport'] as String?),
                landmarksJson: Value(jsonEncode({
                  'start_point': day['start_point'],
                  'via_midpoint': day['via_midpoint'],
                  'end_point': day['end_point'],
                  'important_places': day['important_places'] ?? const [],
                })),
                meetingPoint: Value(day['team_meeting_point'] as String?),
                targetsJson: Value(jsonEncode({
                  'households_planned': day['households_planned'],
                  'vaccine_doses_required': day['vaccine_doses_required'],
                  'vials_given': day['vials_given'],
                  'safety_boxes': day['safety_boxes'],
                })),
                planId: Value(planId),
                projectId: Value(plan['project'] as String?),
                distanceFromMeetingPoint:
                    Value(day['distance_from_meeting_point'] as String?),
                estimatedTravelTime:
                    Value(day['estimated_travel_time'] as String?),
                // The day as sent, plus the plan facts a day is read against.
                // `catchment_map_url` is deliberately absent from the stream —
                // a presigned URL dies in 15 minutes, so the id is cached and
                // resolved on demand (contract §7.5/§7.7).
                payloadJson: Value(jsonEncode({
                  ...day,
                  'plan': {
                    'id': planId,
                    'round_type': plan['round_type'],
                    'year': plan['year'],
                    'team_code': plan['team_code'],
                    'settlement_head': plan['settlement_head'],
                    'state': plan['state'],
                    'lga': plan['lga'],
                    'ward': plan['ward'],
                    'catchment_map_media_id': plan['catchment_map_media_id'],
                  },
                })),
              ),
            );
        written++;
      }
      // Days this plan no longer has. Bounded to the plan we were just told
      // about — deleting anything wider would empty the schedule of every plan
      // the server did not happen to mention.
      await (_db.delete(_db.dipDays)
            ..where((t) => t.planId.equals(planId) & t.id.isNotIn(keep)))
          .go();
    }
    return written;
  }

  /// MOB-13 (M-MOB13-020): mirror the DIP headers in scope, every status.
  ///
  /// Upsert, never replace-all, for the same reason as [_applySchedule]: a
  /// delta page that mentions one plan says nothing about the others. Nothing is
  /// deleted here either — the stream carries no tombstones (§7.15).
  Future<int> _applyPlanHeaders(List<Map<String, dynamic>> headers) async {
    var written = 0;
    for (final plan in headers) {
      final id = plan['id'] as String?;
      final roundType = plan['round_type'] as String?;
      final year = plan['year'];
      // A header without a round or a year has nothing to show the worker and
      // nothing a submission could honestly name.
      if (id == null || roundType == null || year is! int) continue;
      await _db.into(_db.dipPlans).insertOnConflictUpdate(
            DipPlansCompanion.insert(
              id: id,
              projectId: Value(plan['project'] as String?),
              roundType: roundType,
              year: year,
              teamCode: Value((plan['team_code'] as String?) ?? ''),
              settlementHead: Value((plan['settlement_head'] as String?) ?? ''),
              status: (plan['status'] as String?) ?? 'draft',
              stateName: Value((plan['state'] as String?) ?? ''),
              lgaName: Value((plan['lga'] as String?) ?? ''),
              wardName: Value((plan['ward'] as String?) ?? ''),
              dayCount: Value((plan['day_count'] as int?) ?? 0),
              updatedAt: Value(_date(plan['updated_at'])),
              payloadJson: Value(jsonEncode(plan)),
            ),
          );
      written++;
    }
    return written;
  }

  /// The project owning a community, by either of its two ids.
  ///
  /// The inbox names a community by the server's id; a row this device captured
  /// is keyed by its client uuid and carries the server id alongside. Matching
  /// both is the same predicate `CommunityRepository.byId` uses, and for the
  /// same reason.
  Future<String?> _projectForCommunity(String communityId) async {
    if (communityId.isEmpty) return null;
    final row = await (_db.select(_db.communities)
          ..where((t) =>
              t.id.equals(communityId) | t.serverId.equals(communityId))
          ..limit(1))
        .getSingleOrNull();
    return row?.projectId;
  }

  /// Fills in [TrackerRows.projectId] for rows whose community had not arrived
  /// when the inbox did.
  ///
  /// Idempotent and cheap — it touches only rows still null — and runs after
  /// communities in [pullAll], which is the ordering that gives it anything to
  /// do. Without it a row stamped null on the run that delivered it would stay
  /// null forever, since the inbox is a delta and will not mention it again.
  Future<void> _stampUnresolvedRows() async {
    final rows = await (_db.select(_db.trackerRows)
          ..where((t) => t.projectId.isNull()))
        .get();
    for (final row in rows) {
      final projectId = await _projectForCommunity(row.communityId);
      if (projectId == null) continue;
      await (_db.update(_db.trackerRows)
            ..where((t) => t.rowId.equals(row.rowId)))
          .write(TrackerRowsCompanion(projectId: Value(projectId)));
    }
  }

  /// MON-01 (M-MON01-010): mirror the tracker rows in scope.
  ///
  /// **A local pending edit always wins.** The server's copy is the base a
  /// delta was computed against, and overwriting an unsent edit with it would
  /// silently discard the worker's typing — so a row holding
  /// `pendingDeltaJson` keeps it, and only its server-side fields refresh. When
  /// the server's `row_version` has moved past what the delta was built on, the
  /// push will come back `STALE_ROW_VERSION` and the re-apply flow takes over
  /// (M-MON01-030); guessing at a merge here is exactly what that requirement
  /// forbids.
  Future<int> _applyTrackerRows(
    List<Map<String, dynamic>> items, {
    required String kind,
  }) async {
    var written = 0;
    for (final item in items) {
      final rowId = item['row_id'] as String?;
      final row = (item['row'] as Map?)?.cast<String, dynamic>();
      if (rowId == null || row == null) continue;

      final existing = await (_db.select(_db.trackerRows)
            ..where((t) => t.rowId.equals(rowId)))
          .getSingleOrNull();
      final serverVersion = (item['row_version'] as num?)?.toInt() ??
          (row['row_version'] as num?)?.toInt() ??
          1;

      final communityId = (item['community'] as String?) ?? '';

      await _db.into(_db.trackerRows).insertOnConflictUpdate(
            TrackerRowsCompanion.insert(
              rowId: rowId,
              communityId: communityId,
              // From the slot it arrived in, not from the item: the server also sends
              // `tracker_kind`, but trusting the slot means a row can only ever be
              // filed as the kind the endpoint that carried it says it is.
              trackerKind: Value(kind),
              rowVersion: serverVersion,
              fieldsJson: jsonEncode(row),
              updatedAt: _date(item['updated_at']) ?? DateTime.now(),
              trackerId: Value(item['tracker'] as String?),
              pendingDeltaJson: Value(existing?.pendingDeltaJson),
              pendingSubmissionId: Value(existing?.pendingSubmissionId),
              // Resolved now, kept forever, and left null when it cannot be —
              // never used to *skip* the row. "This community is not in the
              // mirror" is ambiguous: it is equally the signature of an inbox
              // pulled without communities (which is exactly what the
              // background isolate does on every run), of a per-project
              // communities fetch that failed and was skipped, and of a
              // community created on the web since the last full pull. Dropping
              // on ambiguity empties a worker's activity list over one
              // transient 500. Null reads as visible; [_stampUnresolvedRows]
              // fills it in once the community arrives.
              projectId: Value(await _projectForCommunity(communityId) ??
                  existing?.projectId),
            ),
          );
      written++;
    }
    return written;
  }

  DateTime? _date(Object? value) {
    if (value is! String || value.isEmpty) return null;
    return DateTime.tryParse(value);
  }

  Future<bool> _applyOutcome(Map<String, dynamic> outcome) async {
    final clientUuid = outcome['client_uuid'] as String?;
    final serverId = outcome['server_id'] as String?;
    final serverState = outcome['state'] as String?;
    if (serverState == null) return false;

    final match = await (_db.select(_db.submissions)
          ..where((t) => clientUuid != null
              ? t.id.equals(clientUuid)
              : t.serverId.equals(serverId ?? ''))
          ..limit(1))
        .getSingleOrNull();
    // An outcome for something this device does not have is not an error: the
    // handset may have been wiped and re-provisioned under the same login.
    if (match == null) return false;

    final state = SubmissionState.fromServerState(serverState);
    final reason = (outcome['reason'] as String? ?? '').trim();
    final reasonCode = (outcome['reason_code'] as String? ?? '').trim();
    final needsFix = state == SubmissionState.needsAttention;

    await (_db.update(_db.submissions)..where((t) => t.id.equals(match.id)))
        .write(SubmissionsCompanion(
      state: Value(state.name),
      serverId: serverId == null ? const Value.absent() : Value(serverId),
      // Only a state that asks for something keeps a reason. An approval
      // clearing a previous rejection's note is the point: My Work must not
      // still say "needs a fix" under an approved chip.
      attentionReason: Value(needsFix && reason.isNotEmpty ? reason : null),
      attentionCode: Value(needsFix && reasonCode.isNotEmpty ? reasonCode : null),
      attentionDetailJson: const Value(null),
      updatedAt: Value(DateTime.now()),
    ));
    await (_db.update(_db.communities)..where((t) => t.id.equals(match.id)))
        .write(CommunitiesCompanion(syncState: Value(state.name)));
    return true;
  }

  // -------------------------------------------------- projects & communities --

  /// `GET /projects/` → [RefProjects]. **Legacy fallback only.**
  ///
  /// This endpoint returns every project on the instance, with no reference to
  /// who is asking, so it cannot answer the question this app now needs
  /// answered. Contract §7.8 puts the assigned set on `/sync/reference`
  /// instead, and [_applyAssignedProjects] adopts it there; once that has
  /// happened this method does nothing and issues no request.
  ///
  /// It stays for backends older than §7.8, where it remains the only source of
  /// project names — a handset that skipped it there would have no projects at
  /// all. The `assigned` flag defaults true on insert, which is correct for
  /// that case: an unscoped server has told us nothing to narrow by.
  ///
  /// The guard reads a KV row rather than a field, because the three callers —
  /// the first-run gate, the sync engine, and the background isolate that
  /// builds its own [PullService] — share no memory.
  Future<PullReport> pullProjects() async {
    final source = await _db.kvGet(SyncKeys.assignedProjectsSource);
    if (source != null) return const PullReport();

    final envelope = await _api.getEnvelope('/api/v1/projects/');
    final projects =
        (envelope.data as List?)?.cast<Map<String, dynamic>>() ?? const [];
    await _db.transaction(() async {
      await _db.delete(_db.refProjects).go();
      await _db.batch((b) => b.insertAll(_db.refProjects, [
            for (final p in projects)
              // Skipped rather than cast, and the difference matters: an `as
              // String` on a null id throws out of the whole pull run, which
              // the engine reports as a server problem and retries forever
              // over one malformed row.
              if (p['id'] != null)
                RefProjectsCompanion.insert(
                  id: p['id'].toString(),
                  name: p['name']?.toString() ?? p['id'].toString(),
                  active: Value(p['status'] != 'archived'),
                ),
          ]));
    });
    return PullReport(projects: projects.length);
  }

  /// `GET /projects/{id}/communities` → the communities mirror, per project.
  ///
  /// Communities are project-scoped captured data, so they are deliberately
  /// **not** in the reference stream. Without this pull, a worker joining a
  /// project someone else already mapped sees an empty community picker in
  /// every tool that asks for one — MOB-05/07/09/11/12 and MON-02/04.
  ///
  /// A project whose fetch fails is skipped, not fatal: sync must never strand
  /// a worker over reference data that capture can live without.
  /// Communities per page of `/projects/{id}/communities` (contract §7.19);
  /// the server caps a page at 1000.
  static const communityPageSize = 500;

  /// Safety valve on that loop: 100k communities a project.
  static const maxCommunityPages = 200;

  Future<PullReport> pullCommunities() async {
    // Assigned projects only. This is the one place scoping is applied at fetch
    // time rather than at read time, and it is safe to do so precisely because
    // the fetch is unconditional and complete: re-assign the worker and the
    // next `pullAll` restores every row. Nothing here is a delta.
    final projects = await (_db.select(_db.refProjects)
          ..where((t) => t.assigned.equals(true)))
        .get();
    var applied = 0;
    for (final project in projects) {
      try {
        // Keyset pages (contract §7.19): a project can hold thousands of
        // imported communities, and one unbounded response per project per
        // sync is the shape that just broke the settlement list. The body stays
        // a bare list, so the end is a short page. An older server ignores the
        // parameters and returns everything at once: either that is short of a
        // page, or the repeat request brings back nothing new — `seen` stops it.
        final seen = <String>{};
        String? after;
        for (var page = 0; page < maxCommunityPages; page++) {
          final envelope = await _api.getEnvelope(
            '/api/v1/projects/${project.id}/communities',
            query: {
              'limit': '$communityPageSize',
              if (after != null) 'after': after,
            },
          );
          final rows =
              (envelope.data as List?)?.cast<Map<String, dynamic>>() ??
                  const [];
          var fresh = 0;
          await _db.transaction(() async {
            for (final row in rows) {
              if (!seen.add(row['id']?.toString() ?? '')) continue;
              await _communities.upsertFromServer(row);
              fresh++;
            }
          });
          applied += fresh;
          if (rows.length < communityPageSize || fresh == 0) break;
          after = rows.last['id']?.toString();
          if (after == null) break;
        }
      } on Exception {
        await _diag.warn(DiagEvent.pullStreamFailed, {'stream': 'communities'});
        continue;
      }
    }
    return PullReport(communities: applied);
  }

  // ------------------------------------------------------------ org profile --

  /// The deploying organisation's own MOB-03 profile (M-MOB03-010, 11.5).
  ///
  /// **Not the reference stream, whatever the requirement says.** M-MOB03-010
  /// reads "refreshed via reference stream", and that stream's `organization` key
  /// is `ExternalOrganization` — the *partner* orgs operating in a community. The
  /// deploying org's own record is a server-side singleton on no stream at all, so
  /// this is a plain authenticated GET mirrored locally, the same special case
  /// `pullCommunities` already is. Written up as D17.
  ///
  /// **The logo is fetched here or not at all.** `logo_url` is a ≤15-minute
  /// presigned url (D14's shape), so caching the url would be useless and caching
  /// only the media id would mean the logo never appears offline — which is the
  /// only state that matters on this device. So the bytes are pulled while the url
  /// is demonstrably alive and stored in the vault.
  ///
  /// Never fatal. An org profile is the most skippable thing in this stream: no
  /// capture depends on it, and a worker whose sync fails over a logo would be
  /// paying for decoration with their day's work.
  Future<PullReport> pullOrgProfile() async {
    final orgProfile = _orgProfileOrNull;
    final vault = _vaultOrNull;
    if (orgProfile == null || vault == null) return const PullReport();
    try {
      final payload = await _get('/api/v1/organization/profile');
      if (payload.isEmpty) return const PullReport();

      String? logoPath;
      final url = payload['logo_url'] as String?;
      final mediaId = payload['logo_media_id'] as String?;
      if (url != null && url.isNotEmpty && mediaId != null) {
        final bytes = await _api.getBytesFromUrl(url);
        if (bytes != null) {
          // Stored without a `media_index` row on purpose. That table is the
          // **upload** backlog — its rows carry an `uploadState` and a retry
          // schedule — so a downloaded logo listed there would appear in Settings
          // → Storage as a photograph "waiting to send", which is both wrong and
          // alarming. It is also why the logo does not count against the 500 MB
          // budget: that budget bounds media the worker *generates*, and this is a
          // single ≤2 MB object that is replaced rather than accumulated.
          logoPath = (await vault.store(bytes, kind: 'logo')).path;
        }
      }

      await orgProfile.upsertFromServer(payload, logoPath: logoPath);
      await _diag.info(DiagEvent.pullStreamApplied,
          {'stream': 'organization', 'logo': logoPath != null});
      return const PullReport(orgProfile: 1);
    } on Exception {
      await _diag.warn(DiagEvent.pullStreamFailed, {'stream': 'organization'});
      return const PullReport();
    }
  }
}
