import 'dart:convert';

import 'package:drift/drift.dart';

import '../../../core/constants/submission_state.dart';
import '../../../core/db/app_database.dart';
import '../domain/quadrant.dart';

/// One row of the stakeholder list: the mirror row plus the **live** state of
/// the submission that captured it.
///
/// The state is joined, never stored (see the `Stakeholders` table docs), so
/// a chip on this screen cannot disagree with the same record's chip in My
/// Work. That disagreement is exactly the defect Phase 5 chased for a day.
class StakeholderEntry {
  const StakeholderEntry({
    required this.row,
    required this.state,
    required this.inFlight,
  });

  final Stakeholder row;
  final SubmissionState state;

  /// The outbox has already stamped this record with a batch number, so a
  /// request carrying it may be in the air right now.
  final bool inFlight;

  Quadrant get quadrant => Quadrant.fromCode(row.quadrant);

  /// Whether this worker may still change the record (M-MOB05-040).
  ///
  /// Narrower than the SRD's "edit own until approved", and deliberately so.
  /// Editing a record the server already holds means sending a correction,
  /// and sync-contract v1's push record has **no `supersedes` key**: the
  /// correction would arrive as a second, unrelated capture, and the server
  /// materializes one `Stakeholder` per submission — a silent duplicate in
  /// the supervisor's matrix. A record still sitting in the outbox has never
  /// left the phone, so changing it duplicates nothing; that is the window
  /// this build offers, and the sheet says as much for the rest.
  ///
  /// [inFlight] closes the last hole: once a batch number is stamped, a
  /// retransmit under the same idempotency key replays the server's original
  /// response for seven days (contract §2), so an edit made now would either
  /// vanish or land depending on whether the first attempt arrived. Neither
  /// is a thing to offer a worker.
  ///
  /// Raised with the backend — see the Phase 6 notes in BUILD_PLAN.md.
  bool get isEditable => state == SubmissionState.queued && !inFlight;

  Map<String, dynamic> get payload =>
      (jsonDecode(row.payloadJson) as Map<String, dynamic>?) ?? const {};
}

/// Local reads and writes over the stakeholder mirror (M-MOB05-040).
class StakeholderRepository {
  StakeholderRepository(this._db);

  final AppDatabase _db;

  /// A community's stakeholders, newest first, optionally one quadrant only.
  ///
  /// [communityId] may be either a server community id or the client_uuid of
  /// a community mapped on this device and not yet pushed — the two name the
  /// same place, and a worker who maps a community and adds its stakeholders
  /// in one offline visit must see them together.
  Future<List<StakeholderEntry>> inCommunity(
    String communityId, {
    Quadrant? quadrant,
  }) async {
    final submissions = _db.submissions;
    final outbox = _db.outboxEntries;
    final query = _db.select(_db.stakeholders).join([
      leftOuterJoin(
        submissions,
        submissions.id.equalsExp(_db.stakeholders.id),
      ),
      leftOuterJoin(
        outbox,
        outbox.submissionId.equalsExp(_db.stakeholders.id),
      ),
    ])
      ..where(_db.stakeholders.communityId.equals(communityId))
      ..orderBy([OrderingTerm.desc(_db.stakeholders.capturedAt)]);
    if (quadrant != null) {
      query.where(_db.stakeholders.quadrant.equals(quadrant.code));
    }

    return [
      for (final row in await query.get())
        StakeholderEntry(
          row: row.readTable(_db.stakeholders),
          // No submission means the row outlived its capture (a wipe of the
          // outbox, say); `synced` is the only state that cannot mislead —
          // it claims nothing is owed.
          state: SubmissionState.values.firstWhere(
            (s) => s.name == row.readTableOrNull(submissions)?.state,
            orElse: () => SubmissionState.synced,
          ),
          // A row with no outbox entry has already been sent and applied; a
          // row with one is only in flight once it carries a batch number.
          inFlight: row.readTableOrNull(outbox)?.batchNo != null,
        ),
    ];
  }

  /// Withdraws a queued stakeholder capture so its author can change it, and
  /// returns the draft id to resume — or null when the moment has passed.
  ///
  /// The whole thing happens in one transaction that **re-reads the outbox
  /// row**: between the list rendering an Edit button and the worker pressing
  /// it, a sync run may have claimed the record. Losing that race must mean
  /// "the button does nothing and the sheet re-reads as sent", never "the
  /// record is pulled out from under a request already carrying it".
  ///
  /// Withdrawing is not the same as deleting: the submission keeps its
  /// client_uuid and its answers and goes back to `draft`, so the record the
  /// server eventually receives is the same one, corrected — not a second.
  Future<String?> withdrawForEdit(String submissionId) =>
      _db.transaction(() async {
        final queued = await (_db.select(_db.outboxEntries)
              ..where((t) => t.submissionId.equals(submissionId)))
            .getSingleOrNull();
        if (queued == null || queued.batchNo != null) return null;

        await (_db.delete(_db.outboxEntries)
              ..where((t) => t.submissionId.equals(submissionId)))
            .go();
        await (_db.update(_db.submissions)
              ..where((t) => t.id.equals(submissionId)))
            .write(SubmissionsCompanion(
          state: Value(SubmissionState.draft.name),
          updatedAt: Value(DateTime.now()),
        ));
        // The mirror row goes with it: a draft is not yet a stakeholder, and
        // leaving the old answers on the list while they are being rewritten
        // is the stale-readout bug all over again. Re-submitting puts it back.
        await remove(submissionId);
        return submissionId;
      });

  /// How many stakeholders a community has, for the community-detail row.
  Future<int> countIn(String communityId) async {
    final count = _db.stakeholders.id.count();
    final row = await (_db.selectOnly(_db.stakeholders)
          ..addColumns([count])
          ..where(_db.stakeholders.communityId.equals(communityId)))
        .getSingle();
    return row.read(count) ?? 0;
  }

  Future<Stakeholder?> byId(String id) => (_db.select(_db.stakeholders)
        ..where((t) => t.id.equals(id))
        ..limit(1))
      .getSingleOrNull();

  /// Promotes a queued MOB-05 capture into a stakeholder on this device, so
  /// the community's list reflects it before any network exists (FR-M-012:
  /// "list reflects it instantly").
  ///
  /// The quadrant is derived here with [Quadrant.derive] — the same total
  /// function the server uses, fallback included — because the payload is
  /// forbidden from carrying one.
  Future<void> materializeFromSubmission({
    required String submissionId,
    required String? projectId,
    required Map<String, dynamic> payload,
    required DateTime capturedAt,
  }) async {
    final communityId = (payload['community'] as String?)?.trim() ?? '';
    // A stakeholder with no community has nowhere to be listed. The capture
    // itself is already queued and will reach the server regardless; only the
    // local mirror row is skipped.
    if (communityId.isEmpty) return;

    final influence = payload[InfluenceInterest.influenceProperty] as String?;
    final interest = payload[InfluenceInterest.interestProperty] as String?;

    await _db.into(_db.stakeholders).insertOnConflictUpdate(
          StakeholdersCompanion.insert(
            id: submissionId,
            communityId: communityId,
            projectId: Value(projectId),
            name: (payload['name'] as String?)?.trim() ?? '',
            roleLabel: Value(_roleOf(payload)),
            influenceLevel: influence ?? '',
            interestLevel: interest ?? '',
            quadrant: Quadrant.derive(influence, interest).code,
            payloadJson: jsonEncode(payload),
            capturedAt: capturedAt,
          ),
        );
  }

  /// Drops the mirror row for a submission that is being replaced or
  /// abandoned, so the list never shows a stakeholder twice.
  Future<void> remove(String submissionId) =>
      (_db.delete(_db.stakeholders)..where((t) => t.id.equals(submissionId)))
          .go();

  /// "Village head", falling back to the free-text title — the list's second
  /// line, which is what a worker recognises a person by.
  static String? _roleOf(Map<String, dynamic> payload) {
    for (final key in ['role_in_community', 'title_designation']) {
      final value = (payload[key] as String?)?.trim();
      if (value != null && value.isNotEmpty) return value;
    }
    return null;
  }
}
