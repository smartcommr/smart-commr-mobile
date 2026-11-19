import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:uuid/uuid.dart';

import '../../../core/constants/submission_state.dart';
import '../../../core/data/project_repository.dart';
import '../../../core/db/app_database.dart';
import '../../../core/services/device_identity_service.dart';
import '../domain/tracker_kind.dart';
import '../domain/tracker_row_view.dart';

/// MON-01's living tracker rows (M-MON01-010..030).
///
/// The behaviour class this app had not met before. Every other tool captures a
/// record **once** and sends it for review; a tracker row is a *live document*
/// edited repeatedly, so what travels is a **row-scoped delta** —
/// `{tracker, row_id, row_version, changes}` — under optimistic concurrency.
///
/// The delta rides the ordinary outbox. `mon01_row_update` is a published
/// document like any other (`mode: system`, never rendered), so it needs no
/// second push channel: one `submissions` row plus one `outbox_entries` row and
/// `PushService` does the rest. That is why the payload keys are exactly the
/// four the schema pins — it is `additionalProperties: false`, so a fifth key
/// is a hard rejection.
class TrackerRowRepository {
  TrackerRowRepository(this._db, this._device, this._projects, this.config);

  final AppDatabase _db;
  final DeviceIdentityService _device;
  final ProjectRepository _projects;

  /// Which living tracker this instance speaks for (MON-01 or MON-03).
  ///
  /// Taken in the constructor rather than per call, because **every** read here has
  /// to filter on it. One mirror table holds both kinds, so a read that forgets the
  /// predicate does not fail — it quietly shows one tracker's activities in the
  /// other's list, which is the failure this whole shape is arranged to prevent.
  final TrackerKindConfig config;

  String get toolCode => config.toolCode;

  /// The machine code the server sends when somebody else edited the row first
  /// (contract §6/§7.2). Note the shape: a delta rejection carries `error_code`
  /// and `current_row`, where a REP-06/07 cross-check carries `code`, `path` and
  /// `message` — the same `errors[]` array, two different entry shapes.
  static const staleErrorCode = 'STALE_ROW_VERSION';

  /// Every mirrored row, newest activity first, with its carrier's state
  /// resolved and any completed delta folded away.
  ///
  /// Reconciles on read rather than reacting to a push. A delta is
  /// **auto-approved server-side** the moment it is applied, which means it
  /// produces no `outcomes` entry — outbound states are streamed and this one
  /// never has an outbound transition to stream (backend phase-16 decision).
  /// So there is no inbox event to listen for, and the batch response is the
  /// only signal. Reading it back here keeps that in one place instead of
  /// threading a callback out of the sync engine.
  ///
  /// **Reconciles every row, then filters the views.** The order is deliberate:
  /// a row hidden before reconciliation stops having its carrier's state folded
  /// away, so if the assignment is restored the row reappears showing a pending
  /// delta that was in fact accepted weeks ago.
  ///
  /// A row with a delta still in the outbox stays visible whatever the scope
  /// says. Hiding it would take it out of the Implementation Plan while its carrier is
  /// still in the queue and its entry is still in My Work — work the app is
  /// actively trying to send, that the worker can no longer see.
  /// [communityId] scopes the list to one community, and accepts **either** of that
  /// community's two ids — see [_communityKeys] for why there are two.
  Future<List<TrackerRowView>> rows({String? communityId}) async {
    await _reconcile();

    final rows = await _ofThisKind().get();
    final scope = await _projects.scope();
    final names = await _communityNames();
    final wanted = communityId == null ? null : await _communityKeys(communityId);
    final views = <TrackerRowView>[];
    for (final row in rows) {
      if (wanted != null && !wanted.contains(row.communityId)) continue;
      if (!scope.visible(row.projectId) && row.pendingSubmissionId == null) {
        continue;
      }
      final carrier = row.pendingSubmissionId == null
          ? null
          : await (_db.select(_db.submissions)
                ..where((t) => t.id.equals(row.pendingSubmissionId!))
                ..limit(1))
              .getSingleOrNull();
      views.add(TrackerRowView(
        rowId: row.rowId,
        trackerId: row.trackerId,
        communityId: row.communityId,
        communityName: names[row.communityId],
        rowVersion: row.rowVersion,
        base: TrackerRowView.decode(row.fieldsJson),
        pending: TrackerRowView.decode(row.pendingDeltaJson),
        pendingSubmissionId: row.pendingSubmissionId,
        pendingState: carrier?.state,
        staleServerRow: _staleRowFrom(carrier),
      ));
    }
    views.sort((a, b) {
      // Anything asking for a person comes first — a row waiting on a re-apply
      // is work nobody else can do.
      final byAttention = _attentionRank(a).compareTo(_attentionRank(b));
      if (byAttention != 0) return byAttention;
      final byCommunity = (a.communityName ?? '')
          .toLowerCase()
          .compareTo((b.communityName ?? '').toLowerCase());
      if (byCommunity != 0) return byCommunity;
      return (a.activity ?? '').toLowerCase().compareTo((b.activity ?? '').toLowerCase());
    });
    return views;
  }

  static int _attentionRank(TrackerRowView row) {
    if (row.needsReapply) return 0;
    if (row.hasPending) return 1;
    return 2;
  }

  /// Queue a row update (M-MON01-020).
  ///
  /// Returns false when nothing actually changed — a worker who opens the sheet
  /// and closes it should not queue an empty delta, which the server would
  /// happily accept and which would bump `row_version` for no reason, stealing
  /// the base out from under somebody else's pending edit.
  Future<bool> saveDelta(String rowId, Map<String, dynamic> proposed) async {
    final row = await _rowOfThisKind(rowId);
    if (row == null) return false;
    final trackerId = row.trackerId;
    if (trackerId == null || trackerId.isEmpty) return false;

    final base = TrackerRowView.decode(row.fieldsJson);
    final view = TrackerRowView(
      rowId: rowId,
      trackerId: trackerId,
      communityId: row.communityId,
      rowVersion: row.rowVersion,
      base: base,
    );
    final changes = view.changesFrom(proposed, allowed: config.editable.map((f) => f.key));
    if (changes.isEmpty) return false;

    final submissionId = const Uuid().v7();
    final now = DateTime.now();
    // **The row's own project first, the chip only as a fallback.** A worker
    // reading a row from project A with project B selected on the chip was
    // queueing a delta labelled B — a record about A's community, filed against
    // B, which the server's per-record assignment check will refuse for the
    // wrong reason if it refuses it at all. The chip describes what the worker
    // is about to capture; it does not describe a row the server sent down.
    //
    // The fallback still goes through the repository rather than a raw KV read:
    // it clears a stored id that has stopped resolving and logs
    // `active_project_vanished`, which is how a project recreated under a new
    // id stops silently stamping captures with a reference the server will 500
    // on (the Phase 5 poison-record chain).
    final projectId = row.projectId ?? (await _projects.activeProject())?.id;

    await _db.transaction(() async {
      // A previous carrier that will never succeed is removed here, not left
      // behind. The stale path rolls the record back **entirely** server-side,
      // so there is no server record for it and nothing of the worker's is lost
      // — their change is carried into the new delta. Leaving it would strand a
      // permanent "could not be sent" in My Work for a record that exists
      // nowhere.
      final previous = row.pendingSubmissionId;
      if (previous != null) {
        await (_db.delete(_db.outboxEntries)
              ..where((t) => t.submissionId.equals(previous)))
            .go();
        await (_db.delete(_db.submissions)
              ..where((t) => t.id.equals(previous)))
            .go();
      }

      final seq = await _device.nextSeq();
      await _db.into(_db.submissions).insert(SubmissionsCompanion.insert(
            id: submissionId,
            toolCode: toolCode,
            formVersion: 1,
            payloadJson: jsonEncode({
              'tracker': trackerId,
              'row_id': rowId,
              'row_version': row.rowVersion,
              'changes': changes,
            }),
            state: SubmissionState.queued.name,
            capturedAt: now,
            seq: seq,
            updatedAt: now,
            projectId: Value(projectId),
            // Stamped so the record lands in the right scoped queue, the same
            // reason Phase 6 started stamping it on every other tool.
            communityId: Value(row.communityId),
          ));
      await _db.into(_db.outboxEntries).insert(
            OutboxEntriesCompanion.insert(
                submissionId: submissionId, queuedAt: now),
          );
      await _updateRow(rowId).write(TrackerRowsCompanion(
        // The base is left exactly as the server sent it. Only the delta moves.
        pendingDeltaJson: Value(jsonEncode(changes)),
        pendingSubmissionId: Value(submissionId),
        updatedAt: Value(now),
      ));
    });
    return true;
  }

  /// Abandon an unsent change (the worker decides their edit was wrong).
  Future<void> discardPending(String rowId) async {
    final row = await _rowOfThisKind(rowId);
    if (row == null) return;
    await _db.transaction(() async {
      final carrier = row.pendingSubmissionId;
      if (carrier != null) {
        await (_db.delete(_db.outboxEntries)
              ..where((t) => t.submissionId.equals(carrier)))
            .go();
        await (_db.delete(_db.submissions)..where((t) => t.id.equals(carrier)))
            .go();
      }
      await _updateRow(rowId).write(const TrackerRowsCompanion(
        pendingDeltaJson: Value(null),
        pendingSubmissionId: Value(null),
      ));
    });
  }

  /// Folds away deltas that have landed, and adopts the refreshed base a stale
  /// rejection carried.
  Future<void> _reconcile() async {
    final rows = await (_ofThisKind()
          ..where((t) => t.pendingSubmissionId.isNotNull()))
        .get();
    for (final row in rows) {
      final carrier = await (_db.select(_db.submissions)
            ..where((t) => t.id.equals(row.pendingSubmissionId!))
            ..limit(1))
          .getSingleOrNull();

      if (carrier == null) {
        // The carrier is gone (a wipe, a purge) — the delta cannot be tracked
        // any more, so stop claiming it is on its way.
        await _updateRow(row.rowId).write(const TrackerRowsCompanion(
          pendingDeltaJson: Value(null),
          pendingSubmissionId: Value(null),
        ));
        continue;
      }

      final state = carrier.state;
      final accepted = state == SubmissionState.synced.name ||
          state == SubmissionState.approved.name;
      if (accepted) {
        // The server applied it and bumped the row. Fold the change into the
        // base and step the version so the row reads correctly straight away;
        // the next inbox pull replaces both with the authoritative copy, since
        // the tracker's `updated_at` moved.
        final base = TrackerRowView.decode(row.fieldsJson);
        final applied = {
          ...base,
          ...TrackerRowView.decode(row.pendingDeltaJson),
          'row_version': row.rowVersion + 1,
        };
        await _updateRow(row.rowId).write(TrackerRowsCompanion(
          fieldsJson: Value(jsonEncode(applied)),
          rowVersion: Value(row.rowVersion + 1),
          pendingDeltaJson: const Value(null),
          pendingSubmissionId: const Value(null),
        ));
        continue;
      }

      // A stale rejection carries the server's row with it. Adopt it as the new
      // base immediately — that is M-MON01-030's "refreshed row shown" — while
      // keeping the worker's change pending so they can see what they had tried.
      final serverRow = _staleRowFrom(carrier);
      if (serverRow != null) {
        final version = (serverRow['row_version'] as num?)?.toInt();
        if (version != null && version != row.rowVersion) {
          await _updateRow(row.rowId).write(TrackerRowsCompanion(
            fieldsJson: Value(jsonEncode(serverRow)),
            rowVersion: Value(version),
          ));
        }
      }
    }
  }

  /// The `current_row` from a `STALE_ROW_VERSION` rejection, if this carrier
  /// carries one.
  Map<String, dynamic>? _staleRowFrom(Submission? carrier) {
    if (carrier == null || carrier.state != SubmissionState.needsAttention.name) {
      return null;
    }
    final detail = carrier.attentionDetailJson;
    if (detail == null || detail.isEmpty) return null;
    final decoded = jsonDecode(detail);
    if (decoded is! List) return null;
    for (final entry in decoded) {
      if (entry is! Map) continue;
      if (entry['error_code'] != staleErrorCode) continue;
      final current = entry['current_row'];
      if (current is Map<String, dynamic>) return current;
      if (current is Map) return current.cast<String, dynamic>();
    }
    return null;
  }

  /// `{either community id: settlement name}`.
  ///
  /// **Both ids, and that is a fix rather than a nicety.** `communities.id` is
  /// `mine?.id ?? serverId` (`CommunityRepository.upsertFromServer`), so a community
  /// this device mapped itself is keyed by its *client uuid* with the server id in a
  /// separate column — while a tracker row's `communityId` always comes from the
  /// inbox and is therefore always the *server* id. Keyed on `row.id` alone, every
  /// row of a device-mapped community resolved to no name at all: the card rendered
  /// without one and sorted under the empty string.
  ///
  /// `PullService._projectForCommunity` already matched on both for the same reason.
  Future<Map<String, String>> _communityNames() async {
    final rows = await _db.select(_db.communities).get();
    final names = <String, String>{};
    for (final row in rows) {
      names[row.id] = row.settlementName;
      final serverId = row.serverId;
      if (serverId != null && serverId.isNotEmpty) names[serverId] = row.settlementName;
    }
    return names;
  }

  /// The ids a tracker row might carry for one community: the local row id and its
  /// server id, whichever way round they happen to be.
  Future<Set<String>> _communityKeys(String communityId) async {
    final row = await (_db.select(_db.communities)
          ..where((t) => t.id.equals(communityId) | t.serverId.equals(communityId))
          ..limit(1))
        .getSingleOrNull();
    return {
      communityId,
      if (row != null) row.id,
      if (row?.serverId != null && row!.serverId!.isNotEmpty) row.serverId!,
    };
  }

  /// How many rows this community has mirrored, for the count on its detail screen.
  ///
  /// **Deliberately does not reconcile**, unlike [rows]: a detail screen should not
  /// write on open, and reconciliation can never change the row *count* — a delta
  /// edits an existing row, it never adds or removes one — so the number is right even
  /// with a folded delta still pending. Do not "fix" this by calling `_reconcile()`.
  Future<int> countIn(String communityId) async {
    final wanted = await _communityKeys(communityId);
    final rows = await _ofThisKind().get();
    return rows.where((r) => wanted.contains(r.communityId)).length;
  }

  /// Every mirrored row of **this** kind.
  ///
  /// The single place the kind predicate is written. One table holds MON-01's rows and
  /// MON-03's, and a read that forgets to filter does not fail — it shows one
  /// tracker's activities inside the other's tool. So there is one accessor and every
  /// read goes through it.
  SimpleSelectStatement<$TrackerRowsTable, TrackerRow> _ofThisKind() =>
      _db.select(_db.trackerRows)
        ..where((t) => t.trackerKind.equals(config.storedKind));

  /// One row of **this** kind, by id.
  ///
  /// The kind is part of the lookup, not a detail of the caller. `rowId` alone is not
  /// this instance's business: a transition repository that found MON-01's `row-1`
  /// would queue a `mon03_row_update` against an `ImplementationTracker` uuid, which
  /// the server refuses as `NOT_FOUND` — a needs-attention reason that is untrue and
  /// that the worker has no way to act on.
  Future<TrackerRow?> _rowOfThisKind(String rowId) =>
      (_ofThisKind()..where((t) => t.rowId.equals(rowId))).getSingleOrNull();

  /// An update statement narrowed to one row of this kind.
  UpdateStatement<$TrackerRowsTable, TrackerRow> _updateRow(String rowId) =>
      _db.update(_db.trackerRows)
        ..where((t) =>
            t.rowId.equals(rowId) &
            t.trackerKind.equals(config.storedKind));

  /// The communities this device actually holds activities for, with counts.
  ///
  /// Feeds the Implementation Plan's community selector. Deliberately built from
  /// the **rows**, not from the communities mirror: a picker offering a community
  /// with nothing in it is a tap that lands on an empty screen, and there is no
  /// way for the worker to tell that from a filter they got wrong.
  ///
  /// A row whose community is not in the mirror still gets an entry, named by its
  /// id. That state is ordinary rather than exceptional — the background isolate
  /// pulls the inbox without communities on every run — and dropping those rows
  /// from the selector would hide work that the list itself is showing.
  Future<List<({String id, String name, int count})>> communitiesWithRows() async {
    final rows = await _ofThisKind().get();
    final names = await _communityNames();
    final counts = <String, int>{};
    for (final row in rows) {
      if (row.communityId.isEmpty) continue;
      counts[row.communityId] = (counts[row.communityId] ?? 0) + 1;
    }
    final out = [
      for (final entry in counts.entries)
        (
          id: entry.key,
          name: names[entry.key] ?? entry.key,
          count: entry.value,
        ),
    ];
    out.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    return out;
  }
}
