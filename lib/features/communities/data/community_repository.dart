import 'dart:convert';

import 'package:drift/drift.dart';

import '../../../core/constants/submission_state.dart';
import '../../../core/db/app_database.dart';
import '../../../core/diagnostics/diag_log.dart';

/// Local reads and writes over the communities mirror (M-MOB04-020).
///
/// A community reaches this table two ways: the device maps one itself
/// (materialized from the MOB-04 capture the moment it is queued), or the
/// server sends one down that another worker mapped (Phase 4.7's pull). Both
/// are the same row shape, distinguished by whether [Communities.serverId] is
/// set.
class CommunityRepository {
  CommunityRepository(this._db, [this._diag]);

  final AppDatabase _db;
  final DiagLog? _diag;

  /// Communities in a project, newest capture first.
  ///
  /// No `projectId.isNull()` branch here, deliberately: [Communities.projectId]
  /// is NOT NULL, so a project-less community cannot exist to be found. The
  /// picker in `ReferenceRepository.optionsFor` does carry such a branch, from
  /// Phase 7's fix for captures made with no project active — against this
  /// column it can never match, and it is dead. The gap was closed at the other
  /// end instead: MOB-04 now refuses to open without a project, and a draft
  /// started before one was chosen adopts it on resume
  /// (`DraftRepository._adoptProject`).
  ///
  /// **A null [projectId] returns nothing, and this was a real hole.** It used
  /// to return *every* community on the device, which was harmless while every
  /// community on the device belonged to a project the worker held. With
  /// assignment scoping it stopped being harmless: a worker whose project has
  /// just been revoked has exactly `projectId == null`, so at the precise
  /// moment scoping matters most the list fell open to everything — including
  /// the project they had just been removed from. No project selected is not a
  /// wildcard; it is a question the caller has to answer first, and the screen
  /// says so.
  Future<List<Community>> inProject(String? projectId) {
    if (projectId == null) return Future.value(const []);
    return (_db.select(_db.communities)
          ..where((t) => t.projectId.equals(projectId))
          ..orderBy([(t) => OrderingTerm.desc(t.capturedAt)]))
        .get();
  }

  Future<Community?> byId(String id) => (_db.select(_db.communities)
        ..where((t) => t.id.equals(id) | t.serverId.equals(id))
        ..limit(1))
      .getSingleOrNull();

  /// The duplicate rule, matching the server's `_duplicate_exists`: same
  /// project, same ward, same settlement name ignoring case and padding.
  /// Returns the existing community, or null.
  Future<Community?> findDuplicate({
    required String? projectId,
    required String? wardRef,
    required String? settlementName,
  }) async {
    final name = (settlementName ?? '').trim().toLowerCase();
    if (name.isEmpty || wardRef == null) return null;
    final candidates = await (_db.select(_db.communities)
          ..where((t) =>
              t.wardRef.equals(wardRef) &
              (projectId == null
                  ? const Constant(true)
                  : t.projectId.equals(projectId))))
        .get();
    for (final row in candidates) {
      if (row.settlementName.trim().toLowerCase() == name) return row;
    }
    return null;
  }

  /// Promotes a queued MOB-04 capture into a community row, keyed on the
  /// submission's client_uuid so re-running is a no-op.
  ///
  /// Deliberately mirrors the server's `materialize_community`: the same
  /// payload keys, the same tolerance. The device shows what it captured
  /// immediately — waiting for the round trip would leave a worker unable to
  /// pick the community they just mapped for the next tool in the visit.
  Future<void> materializeFromSubmission({
    required String submissionId,
    required String? projectId,
    required Map<String, dynamic> payload,
    required DateTime capturedAt,
    required String syncState,
    bool flaggedDuplicate = false,
  }) async {
    // Unreachable now that MOB-04 refuses to open without a project, and it must
    // never again be silent if that ever stops being true: a capture that lands
    // nowhere is invisible in the list AND in every tool's community picker,
    // with nothing on screen or in the log to say why.
    if (projectId == null || projectId.isEmpty) {
      await _diag?.warn(DiagEvent.communityMirrorSkipped, {
        'submission': submissionId,
        'reason': 'no_project',
      });
      return;
    }
    final existing = await (_db.select(_db.communities)
          ..where((t) => t.id.equals(submissionId))
          ..limit(1))
        .getSingleOrNull();
    if (existing != null) return;

    await _db.into(_db.communities).insert(
          CommunitiesCompanion.insert(
            id: submissionId,
            projectId: projectId,
            stateRef: Value(payload['state'] as String?),
            lgaRef: Value(payload['lga'] as String?),
            wardRef: Value(payload['ward'] as String?),
            settlementName: (payload['settlement_name'] as String?) ?? '',
            estimatedPopulation:
                Value((payload['estimated_population'] as num?)?.toInt()),
            accessibilityStatus:
                Value(payload['accessibility_status'] as String?),
            flaggedDuplicate: Value(flaggedDuplicate),
            payloadJson: jsonEncode(payload),
            syncState: syncState,
            capturedAt: capturedAt,
          ),
        );
  }

  /// Re-point records still on this phone that name community [from] to [to].
  ///
  /// Used when a rejected MOB-04 is fixed: the fix has its own client_uuid,
  /// and the server back-fills records against the uuid it approves (W-SYS-026),
  /// so a dependent left naming the rejected one would never be linked. Only
  /// records the server has not seen are touched — drafts, queued rows not yet
  /// stamped into a batch, and ones sent back for a fix. Already-sent records
  /// cannot be rewritten from here.
  ///
  /// Both the `communityId` column and the answer in the payload move, since the
  /// push sends the column and a resumed draft reads the payload.
  Future<int> repointDependents({required String from, required String to}) async {
    final inBatch = (await (_db.select(_db.outboxEntries)
              ..where((t) => t.batchNo.isNotNull()))
            .get())
        .map((e) => e.submissionId)
        .toSet();
    final rows = await (_db.select(_db.submissions)
          ..where((t) =>
              t.communityId.equals(from) &
              t.id.equals(to).not() &
              t.state.isIn([
                SubmissionState.draft.name,
                SubmissionState.queued.name,
                SubmissionState.needsAttention.name,
              ])))
        .get();
    var moved = 0;
    for (final row in rows) {
      if (inBatch.contains(row.id)) continue;
      final payload = Map<String, dynamic>.from(
          jsonDecode(row.payloadJson) as Map? ?? const {});
      if (payload['community'] == from) payload['community'] = to;
      await (_db.update(_db.submissions)..where((t) => t.id.equals(row.id)))
          .write(SubmissionsCompanion(
        communityId: Value(to),
        payloadJson: Value(jsonEncode(payload)),
      ));
      moved++;
    }
    return moved;
  }

  /// Applies a community the server sent down (Phase 4.7 / the sync engine's
  /// pull), matched to the device's own row so it is updated in place rather
  /// than duplicated.
  ///
  /// **`source_submission_id` is the match that matters**, and it is the only
  /// one that can work for a community this device mapped. The local row is
  /// keyed on the capture's client_uuid; the server's `Community.id` is minted
  /// at approval and no pull carries it before then, so matching on that alone
  /// inserted a second row — the same settlement twice, one "Waiting to send"
  /// and one "Sent".
  ///
  /// **It takes two hops, because `source_submission_id` is the *server's*
  /// Submission id, not the client_uuid.** `projects` cannot cheaply serialize
  /// the client_uuid — `Community.source_submission_id` is a bare UUID column
  /// and that module deliberately does not import `workflow.models` — so the
  /// device resolves it against its own outbox, where `submissions.serverId`
  /// was stamped from the push id_map. Both ids are local; nothing extra is
  /// fetched, and it works offline.
  ///
  /// The `serverId`/`id` match stays as the fallback for a community created on
  /// the web (no source submission) and for rows pulled before this key existed.
  Future<void> upsertFromServer(Map<String, dynamic> row) async {
    final serverId = row['id'] as String?;
    final projectId = row['project'] as String?;
    if (serverId == null || projectId == null) return;

    final sourceSubmission = row['source_submission_id'] as String?;
    final capture = sourceSubmission == null
        ? null
        : await (_db.select(_db.submissions)
              ..where((t) => t.serverId.equals(sourceSubmission))
              ..limit(1))
            .getSingleOrNull();
    final clientUuid = capture?.id;

    final mine = await (_db.select(_db.communities)
          ..where((t) =>
              (clientUuid == null
                  ? const Constant(false)
                  : t.id.equals(clientUuid)) |
              t.serverId.equals(serverId) |
              t.id.equals(serverId))
          ..limit(1))
        .getSingleOrNull();

    final companion = CommunitiesCompanion(
      id: Value(mine?.id ?? serverId),
      serverId: Value(serverId),
      projectId: Value(projectId),
      stateRef: Value(row['state'] as String?),
      lgaRef: Value(row['lga'] as String?),
      wardRef: Value(row['ward'] as String?),
      settlementName: Value((row['settlement_name'] as String?) ?? ''),
      estimatedPopulation:
          Value((row['estimated_population'] as num?)?.toInt()),
      accessibilityStatus: Value(row['accessibility_status'] as String?),
      payloadJson: Value(jsonEncode(row)),
      syncState: Value(SubmissionState.synced.name),
      capturedAt: Value(
        DateTime.tryParse(row['created_at'] as String? ?? '') ?? DateTime.now(),
      ),
    );
    await _db.into(_db.communities).insertOnConflictUpdate(companion);
  }

  /// Keeps the mirror's sync badge in step with its submission.
  Future<void> setSyncState(String id, String syncState) =>
      (_db.update(_db.communities)..where((t) => t.id.equals(id)))
          .write(CommunitiesCompanion(syncState: Value(syncState)));

  Map<String, dynamic> decodePayload(Community row) =>
      (jsonDecode(row.payloadJson) as Map<String, dynamic>?) ?? const {};
}
