import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:uuid/uuid.dart';

import '../../../core/constants/submission_state.dart';
import '../../../core/db/app_database.dart';
import '../../../core/services/device_identity_service.dart';
import 'submission_materializer.dart';

/// Draft engine (M-SYS-021, BUILD_PLAN 3.5): every answer lands in the
/// encrypted submissions table the moment it's given. Kill the app at any
/// point — reopening the tool resumes the same draft. Submit is a state
/// change plus an outbox row, never a network call.
class DraftRepository {
  DraftRepository(this._db, this._device, {this.materializers = const [], this.cleanups = const []});

  final AppDatabase _db;
  final DeviceIdentityService _device;

  /// What else to throw away when a record is discarded or deleted locally —
  /// Phase 27's activity pictures, held against the draft's id in the media vault.
  /// Run **after** the record's own transaction commits, because a file delete
  /// cannot roll back with it; a failed cleanup leaves an orphan file, never a
  /// record pointing at nothing.
  final List<Future<void> Function(String submissionId)> cleanups;

  Future<void> _cleanUp(String id) async {
    for (final cleanup in cleanups) {
      await cleanup(id);
    }
  }

  /// Tool-specific promotions that run inside the submit transaction
  /// (see [SubmissionMaterializer]).
  final List<SubmissionMaterializer> materializers;

  /// The open draft for a tool (one at a time per tool in 3A), or null.
  Future<Submission?> openDraft(String toolCode) =>
      (_db.select(_db.submissions)
            ..where((t) =>
                t.toolCode.equals(toolCode) &
                t.state.equals(SubmissionState.draft.name))
            ..orderBy([(t) => OrderingTerm.desc(t.updatedAt)])
            ..limit(1))
          .getSingleOrNull();

  /// The draft with this id, or null if it is gone or no longer a draft.
  Future<Submission?> draftById(String id) => (_db.select(_db.submissions)
        ..where((t) =>
            t.id.equals(id) & t.state.equals(SubmissionState.draft.name))
        ..limit(1))
      .getSingleOrNull();

  Future<Submission> resumeOrCreate({
    required String toolCode,
    required int formVersion,
    String? projectId,

    /// Resume this exact draft rather than "the tool's open draft" — a
    /// stakeholder withdrawn from the outbox for editing must reopen itself,
    /// not whichever draft of the same tool was touched last.
    String? draftId,
  }) async {
    if (draftId != null) {
      final requested = await draftById(draftId);
      if (requested != null) return _adoptProject(requested, projectId);
    }
    final existing = await openDraft(toolCode);
    if (existing != null) return _adoptProject(existing, projectId);

    final now = DateTime.now();
    final row = SubmissionsCompanion.insert(
      id: const Uuid().v7(), // client_uuid, minted at capture (SAD §7.1)
      toolCode: toolCode,
      formVersion: formVersion,
      projectId: Value(projectId),
      payloadJson: '{}',
      state: SubmissionState.draft.name,
      capturedAt: now,
      seq: 0, // the trusted seq is assigned at submit time
      updatedAt: now,
    );
    await _db.into(_db.submissions).insert(row);
    return (await openDraft(toolCode))!;
  }

  /// A draft opened before a project was chosen adopts the one active now.
  ///
  /// A submission is stamped with whatever project was active when its **draft**
  /// was created, and that can be none. There is one open draft per tool, so a
  /// project-less MOB-04 draft is what every later mapping resumes into — and a
  /// capture with no project never reaches the communities mirror
  /// (`CommunityRepository.materializeFromSubmission` refuses it, because
  /// `Communities.projectId` is NOT NULL). That is how a device came to show no
  /// mapped community at all, in the list and in every picker that asks for one.
  ///
  /// Only a **blank** project is filled in. Re-stamping a draft that already
  /// carries one would silently move a half-finished capture into a different
  /// project — M-SYS-010 isolation, and not a correction any worker asked for.
  Future<Submission> _adoptProject(Submission draft, String? projectId) async {
    final current = draft.projectId;
    if (current != null && current.isNotEmpty) return draft;
    if (projectId == null || projectId.isEmpty) return draft;
    await (_db.update(_db.submissions)..where((t) => t.id.equals(draft.id)))
        .write(SubmissionsCompanion(
      projectId: Value(projectId),
      updatedAt: Value(DateTime.now()),
    ));
    return draft.copyWith(projectId: Value(projectId));
  }

  /// Autosave: called on every field change.
  Future<void> savePayload(String id, Map<String, dynamic> payload) =>
      (_db.update(_db.submissions)..where((t) => t.id.equals(id))).write(
        SubmissionsCompanion(
          payloadJson: Value(jsonEncode(payload)),
          updatedAt: Value(DateTime.now()),
        ),
      );

  /// Submit = draft → queued + outbox row + any tool-specific promotion,
  /// atomically (M-SYS-020). The monotonic seq is stamped here — push order
  /// follows capture-completion order, and the row survives kill/reboot
  /// (AC-M-SYS-020-A).
  Future<void> submit(
    String id, {
    Map<String, dynamic> context = const {},
  }) async {
    await _db.transaction(() async {
      final seq = await _device.nextSeq();
      final draft = await (_db.select(_db.submissions)
            ..where((t) => t.id.equals(id)))
          .getSingle();
      await (_db.update(_db.submissions)..where((t) => t.id.equals(id)))
          .write(SubmissionsCompanion(
        state: Value(SubmissionState.queued.name),
        seq: Value(seq),
        // The batch record carries `community` beside the payload
        // (sync-contract §2), and the server prefers it over the payload key
        // when materializing. Stamped here, from the answer the worker gave,
        // rather than left null for every tool that has one — a null column
        // was silently shipping on every record until Phase 6.
        communityId: Value(draft.communityId ?? _communityOf(draft)),
        capturedAt: Value(DateTime.now()),
        updatedAt: Value(DateTime.now()),
      ));
      await _db.into(_db.outboxEntries).insert(
            OutboxEntriesCompanion.insert(
                submissionId: id, queuedAt: DateTime.now()),
          );

      final row = await (_db.select(_db.submissions)
            ..where((t) => t.id.equals(id)))
          .getSingle();
      for (final materializer in materializers) {
        if (materializer.handles(row.toolCode)) {
          await materializer.apply(row, decodePayload(row), context);
        }
      }
    });
  }

  /// Throw away an unfinished capture the worker no longer wants.
  ///
  /// **Drafts only, and the check is inside the transaction.** A draft is the
  /// one state nothing else has seen: no outbox row, no mirror row (materializers
  /// run at [submit]), nothing pushed. Once a capture is queued it belongs to the
  /// sync engine, and abandoning it is a different act with a different vocabulary
  /// — `StakeholderRepository.withdrawForEdit` is that path, and it refuses once a
  /// `batchNo` is stamped. Re-reading the row inside the transaction is what makes
  /// the refusal honest: the state could have moved between the tap and the write.
  ///
  /// Returns false when the row is gone or no longer a draft, so the caller can
  /// say so rather than report a deletion that did not happen.
  ///
  /// The outbox delete is defensive: a draft should never have an entry, and if
  /// one somehow exists, leaving it behind would strand a row pointing at a
  /// submission that no longer exists.
  Future<bool> discard(String id) async {
    final gone = await _discard(id);
    if (gone) await _cleanUp(id);
    return gone;
  }

  Future<bool> _discard(String id) async {
    return _db.transaction(() async {
      final row = await (_db.select(_db.submissions)
            ..where((t) =>
                t.id.equals(id) & t.state.equals(SubmissionState.draft.name))
            ..limit(1))
          .getSingleOrNull();
      if (row == null) return false;
      await (_db.delete(_db.outboxEntries)
            ..where((t) => t.submissionId.equals(id)))
          .go();
      await (_db.delete(_db.submissions)..where((t) => t.id.equals(id))).go();
      return true;
    });
  }

  /// Deletes a record and everything local that only existed to serve it.
  ///
  /// The escape hatch for work that can never succeed. A capture the server has
  /// refused for a reason no edit can fix — a community reference that resolves
  /// to nothing, a project the worker has lost — is not a draft, so [discard]
  /// will not touch it, and it is not queued, so the sync engine will never
  /// carry it away either. Before this it could only sit in Needs a fix
  /// forever, and a worker retrying a community three times left three of them
  /// there, each with a different error.
  ///
  /// **The materialized community goes with it, and that is the point.**
  /// `CommunityRepository.materialize` keys the mirror row on the submission id,
  /// so a MOB-04 that never reached the server leaves a community only this
  /// phone believes in — one that shows up in the list, fills the picker, and
  /// gets named by later captures the server will then refuse. Deleting the
  /// capture without it would leave the cause behind and remove only the
  /// symptom.
  ///
  /// Guarded on `serverId`: a community the server has acknowledged is its
  /// record, not ours, and survives. So does anything already sent — this
  /// removes a local row, never a server one.
  ///
  /// Returns false when the row is already gone, so the caller can say so
  /// rather than report a deletion that did not happen.
  Future<bool> deleteLocalRecord(String id) async {
    final gone = await _deleteLocalRecord(id);
    if (gone) await _cleanUp(id);
    return gone;
  }

  Future<bool> _deleteLocalRecord(String id) async {
    return _db.transaction(() async {
      final row = await (_db.select(_db.submissions)
            ..where((t) => t.id.equals(id))
            ..limit(1))
          .getSingleOrNull();
      if (row == null) return false;

      await (_db.delete(_db.outboxEntries)
            ..where((t) => t.submissionId.equals(id)))
          .go();
      await (_db.delete(_db.communities)
            ..where((t) => t.id.equals(id) & t.serverId.isNull()))
          .go();
      await (_db.delete(_db.submissions)..where((t) => t.id.equals(id))).go();
      return true;
    });
  }

  Map<String, dynamic> decodePayload(Submission row) =>
      (jsonDecode(row.payloadJson) as Map<String, dynamic>?) ?? {};

  /// The `community` answer, if this tool asked for one.
  ///
  /// Read by property name rather than by walking the document, because that
  /// is exactly what the server does with the same payload
  /// (`submission.community_id or payload.get("community")`) — one spelling,
  /// agreed by both ends.
  static String? _communityOf(Submission row) {
    final value = ((jsonDecode(row.payloadJson) as Map<String, dynamic>?) ??
        const {})['community'];
    return value is String && value.isNotEmpty ? value : null;
  }
}
