import 'package:drift/drift.dart';
import 'package:uuid/uuid.dart';

import '../../../core/constants/submission_state.dart';
import '../../../core/db/app_database.dart';

/// The four triage buckets (FR-M-021, BUILD_PLAN 5.6).
///
/// Deliberately four and not six: the device's state machine has more states
/// than a worker needs to distinguish. "Sent", "in review" and "approved" all
/// mean *nothing for you to do*, so they share a tab and differ only by chip.
enum TriageTab {
  /// Unfinished captures. The tab a worker actually opens this screen for.
  drafts,

  /// Queued, waiting for a network.
  pending,

  /// Rejected on ingest or sent back by a reviewer — the only tab that asks
  /// something of the worker.
  needsAttention,

  /// Sent, in review, or approved.
  done;

  /// The `?tab=` value that opens this tab on `/my-work`.
  ///
  /// Home's count tiles link here, so the spelling is part of a URL and stays
  /// stable even if the enum is ever renamed. Kebab-case because that is what
  /// the rest of the app's paths use (`/my-work`, `/tool/mob-04`).
  String get queryValue => switch (this) {
        TriageTab.drafts => 'drafts',
        TriageTab.pending => 'pending',
        TriageTab.needsAttention => 'needs-attention',
        TriageTab.done => 'done',
      };

  /// Inverse of [queryValue]; null for anything unrecognised, so a stale or
  /// mistyped link lands on the default tab rather than throwing.
  static TriageTab? fromQuery(String? value) {
    for (final tab in TriageTab.values) {
      if (tab.queryValue == value) return tab;
    }
    return null;
  }
}

/// Reads and writes for the My Work screen.
///
/// ## Superseding without mutating
///
/// A rejected submission is never edited (M-DATA-003): the record of what was
/// sent and why it came back has to survive, or a supervisor loses the audit
/// trail and the worker loses the explanation. Fixing therefore creates a
/// **new** submission with a fresh `client_uuid` whose `linkedTo` points at the
/// original.
///
/// That leaves one question: when does the rejected row stop appearing in
/// "Needs a fix"? The answer here needs no extra column and no write — a row
/// is superseded exactly when some other row links to it. So the predicate is
/// a `NOT EXISTS`, the rejected row stays byte-for-byte as the server left it,
/// and the count on the banner can never drift from the list on the screen
/// because both ask this one question.
class MyWorkRepository {
  MyWorkRepository(this._db);

  final AppDatabase _db;

  Future<List<Submission>> itemsFor(TriageTab tab) {
    final query = _db.select(_db.submissions);
    switch (tab) {
      case TriageTab.drafts:
        query.where((t) => t.state.equals(SubmissionState.draft.name));
      case TriageTab.pending:
        query.where((t) => t.state.equals(SubmissionState.queued.name));
      case TriageTab.needsAttention:
        query.where((t) =>
            t.state.equals(SubmissionState.needsAttention.name) &
            _notSuperseded(t));
      case TriageTab.done:
        // `superseded` belongs here rather than nowhere. A row superseded
        // *locally* already vanishes from every tab, and rightly: its
        // replacement is sitting in Drafts, so listing both would double-count
        // one piece of work. A supersession decided server-side has no local
        // replacement to stand in for it, so dropping it would make a record
        // the worker captured disappear without trace. Done is where settled
        // things live.
        query.where((t) => t.state.isIn([
              SubmissionState.synced.name,
              SubmissionState.underReview.name,
              SubmissionState.approved.name,
              SubmissionState.superseded.name,
            ]));
    }
    query.orderBy([(t) => OrderingTerm.desc(t.updatedAt)]);
    return query.get();
  }

  /// Live count for the banner and the tab badge — one definition, two
  /// readers (see the class docs).
  Future<int> needsAttentionCount() async {
    final count = _db.submissions.id.count();
    final row = await (_db.selectOnly(_db.submissions)
          ..addColumns([count])
          ..where(_db.submissions.state
                  .equals(SubmissionState.needsAttention.name) &
              _notSuperseded(_db.submissions)))
        .getSingle();
    return row.read(count) ?? 0;
  }

  /// "No other row links to this one."
  ///
  /// The inner table must be an **alias**: without it the generated SQL reads
  /// `WHERE submissions.linked_to = submissions.id`, which correlates the
  /// subquery with itself instead of with the outer row, is true for nothing,
  /// and quietly filters nothing at all.
  Expression<bool> _notSuperseded($SubmissionsTable outer) {
    final replacement = _db.alias(_db.submissions, 'replacement');
    return notExistsQuery(
      _db.selectOnly(replacement)
        ..addColumns([replacement.id])
        ..where(replacement.linkedTo.equalsExp(outer.id)),
    );
  }

  /// Fix-and-resubmit: a fresh draft carrying the rejected record's answers.
  ///
  /// Everything the worker already typed comes across, including the geo fix
  /// and the community link — a rejection over one bad field must not cost
  /// them the other forty. The new row starts at `seq` 0 and is stamped with
  /// the real one at submit, so a fix jumps to the back of the push queue
  /// where it belongs rather than inheriting the original's place.
  Future<Submission> startFix(Submission rejected) async {
    final now = DateTime.now();
    final id = const Uuid().v7();
    await _db.into(_db.submissions).insert(SubmissionsCompanion.insert(
          id: id,
          toolCode: rejected.toolCode,
          formVersion: rejected.formVersion,
          communityId: Value(rejected.communityId),
          projectId: Value(rejected.projectId),
          payloadJson: rejected.payloadJson,
          state: SubmissionState.draft.name,
          capturedAt: now,
          seq: 0,
          geoLat: Value(rejected.geoLat),
          geoLng: Value(rejected.geoLng),
          geoAccuracyM: Value(rejected.geoAccuracyM),
          geoDegraded: Value(rejected.geoDegraded),
          createdBy: Value(rejected.createdBy),
          linkedTo: Value(rejected.id),
          updatedAt: now,
        ));
    return (_db.select(_db.submissions)..where((t) => t.id.equals(id)))
        .getSingle();
  }

  /// The replacement created for a rejected row, if a fix is already underway
  /// — so the screen can offer "continue your fix" instead of starting a
  /// second one.
  Future<Submission?> replacementFor(String rejectedId) =>
      (_db.select(_db.submissions)
            ..where((t) => t.linkedTo.equals(rejectedId))
            ..orderBy([(t) => OrderingTerm.desc(t.updatedAt)])
            ..limit(1))
          .getSingleOrNull();
}
