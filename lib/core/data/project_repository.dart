import 'package:drift/drift.dart';

import '../db/app_database.dart';
import '../diagnostics/diag_log.dart';
import '../sync/sync_keys.dart';

typedef Project = ({String id, String name});

/// Which projects this user may work in — in three states, not two.
///
/// The third state is the point. "We have never been told" and "we were told,
/// and the answer is none" are different facts with opposite safe behaviours,
/// and every way of representing them in one value gets one of them wrong. An
/// older backend sends no `projects` key at all; read as an empty set, that
/// un-assigns every device in the fleet on the next sync, and the symptom —
/// blank lists everywhere, no error — looks exactly like a working app with no
/// data.
///
/// So: [unknown] hides nothing, and an empty known set also hides nothing
/// (a worker with no assignments is *blocked from starting new work* by the
/// server at login; blanking the device they already hold adds nothing and
/// destroys their view of work they have already done). Only a known,
/// non-empty set filters.
class AssignmentScope {
  const AssignmentScope._(this._ids);

  /// Never received an assignment set — a fresh install before its first pull,
  /// or any backend older than contract §7.8.
  static const unknown = AssignmentScope._(null);

  const AssignmentScope.of(Set<String> ids) : _ids = ids;

  final Set<String>? _ids;

  bool get isKnown => _ids != null;

  /// Known, and holds nothing: this user has been removed from every project.
  bool get isEmpty => _ids?.isEmpty ?? false;

  /// The assigned ids, or empty when unknown. Callers that need to *filter*
  /// should use [visible] instead — this is for logging and for the few places
  /// that genuinely need the set itself.
  Set<String> get ids => _ids ?? const {};

  /// Whether a row belonging to [projectId] should be shown.
  ///
  /// Fails open in every ambiguous case, which is the rule this whole feature
  /// is built on: a null project means the row's owner could not be resolved,
  /// not that it was resolved to something forbidden.
  bool visible(String? projectId) {
    if (projectId == null) return true;
    final ids = _ids;
    if (ids == null || ids.isEmpty) return true;
    return ids.contains(projectId);
  }
}

/// Project context reads/writes (M-SYS-010, FR-M-003).
///
/// Assigned projects mirror in [RefProjects] via the reference stream; the
/// active choice is a durable KV entry so it survives restarts and stamps
/// every capture.
class ProjectRepository {
  ProjectRepository(this._db, [this._diag]);

  final AppDatabase _db;

  /// Optional so the many tests that only read and write a choice need not wire
  /// a log; the app always passes one.
  final DiagLog? _diag;

  static const activeProjectKey = 'active_project_id';

  /// Projects the worker may choose between: assigned **and** not archived.
  ///
  /// Both conditions, because they answer different questions and the switch
  /// sheet is the one place where getting either wrong stamps a capture the
  /// server will refuse.
  Future<List<Project>> available() async {
    final rows = await (_db.select(_db.refProjects)
          ..where((t) => t.active.equals(true) & t.assigned.equals(true))
          ..orderBy([(t) => OrderingTerm.asc(t.name)]))
        .get();
    return [for (final r in rows) (id: r.id, name: r.name)];
  }

  /// The current assignment scope. **Every scoped read goes through here.**
  ///
  /// One method rather than a predicate copied per repository, because this
  /// codebase has twice been bitten by two readers of one fact drifting apart
  /// — the first-run gate's step list against the gate screen's labels, and the
  /// sync banner against My Work. A third would be a choice.
  Future<AssignmentScope> scope() async {
    final source = await _db.kvGet(SyncKeys.assignedProjectsSource);
    if (source == null) return AssignmentScope.unknown;
    final rows = await (_db.select(_db.refProjects)
          ..where((t) => t.assigned.equals(true)))
        .get();
    return AssignmentScope.of({for (final r in rows) r.id});
  }

  /// Replaces the assigned set with the authoritative one from
  /// `/sync/reference` (contract §7.8), which is sent whole on every pull.
  ///
  /// Upsert-and-flag, never delete-and-reinsert. The rows carry the project
  /// *name*, and historical work references projects this user may since have
  /// lost — a submission in Needs a fix, a community captured last month. Drop
  /// the row and every one of those becomes an anonymous id on screen. Flagging
  /// `assigned: false` hides the project from anywhere new work can start while
  /// keeping it legible everywhere old work is shown.
  ///
  /// [projects] is the raw list off the wire; entries missing an id are skipped
  /// rather than thrown on, because one malformed entry must not take down a
  /// whole pull run.
  Future<void> applyAssigned(List<dynamic> projects) async {
    final seen = <String>{};
    await _db.transaction(() async {
      for (final raw in projects) {
        if (raw is! Map) continue;
        final id = raw['id']?.toString();
        if (id == null || id.isEmpty) continue;
        seen.add(id);
        await _db.into(_db.refProjects).insertOnConflictUpdate(
              RefProjectsCompanion(
                id: Value(id),
                name: Value(raw['name']?.toString() ?? id),
                active: Value(raw['status']?.toString() != 'archived'),
                assigned: const Value(true),
              ),
            );
      }
      await (_db.update(_db.refProjects)
            ..where((t) => seen.isEmpty ? const Constant(true) : t.id.isNotIn(seen)))
          .write(const RefProjectsCompanion(assigned: Value(false)));
      await _db.kvPut(SyncKeys.assignedProjectsSource, 'reference');
      await _db.kvPut(
        SyncKeys.assignedProjectsSyncedAt,
        DateTime.now().toUtc().toIso8601String(),
      );
    });
  }

  /// The lone assigned project, adopted as the active one.
  ///
  /// The rule ("one project and nothing chosen → choose it, no ceremony") used
  /// to live only in [ProjectContextCubit.load], which made it a *timing*
  /// property rather than a fact about the device: for the first frames after
  /// launch, before that async load emitted, the device genuinely had no
  /// project — and anything asking during that window got told so. That was
  /// invisible while only MOB-04 asked, and became a refusal on nine tools the
  /// moment the capture gate widened. A worker who opens a tool straight off
  /// the launcher would be told to choose a project they have already got.
  ///
  /// So it lives here, where every caller resolves the same answer at any
  /// moment. The cubit still runs it — it needs the list anyway — and the write
  /// is idempotent, so the two cannot disagree.
  Future<Project?> _adoptLoneProject() async {
    final rows = await (_db.select(_db.refProjects)
          ..where((t) => t.active.equals(true) & t.assigned.equals(true)))
        .get();
    if (rows.length != 1) return null;
    await _db.kvPut(activeProjectKey, rows.single.id);
    return (id: rows.single.id, name: rows.single.name);
  }

  /// The chosen project, or null when nothing is chosen **or the choice no
  /// longer exists**.
  ///
  /// Those two cases look identical on screen and are not the same thing, which
  /// cost real time on 2026-07-30. A project recreated server-side gets a new
  /// id, the reference pull replaces the mirror, and the id stored here stops
  /// resolving — so a worker who *had* selected a project finds the chip reading
  /// "No project selected" with no explanation, and captures made before anyone
  /// notices are stamped with a project the server will reject. (It rejects it
  /// with a 500, which is how that turned into a stuck outbox — see the Phase 5
  /// notes in BUILD_PLAN.md.)
  ///
  /// The dangling entry is cleared so the state is one fact rather than two that
  /// disagree, and the event is logged so the next occurrence is visible instead
  /// of mysterious. [danglingProjectId] is what the log records — never a name,
  /// which is not ours to put in a diagnostics buffer.
  Future<Project?> activeProject() async {
    final id = await _db.kvGet(activeProjectKey);
    if (id == null) return _adoptLoneProject();
    final row = await (_db.select(_db.refProjects)
          ..where((t) => t.id.equals(id)))
        .getSingleOrNull();
    if (row == null) {
      await _db.kvDelete(activeProjectKey);
      await _diag?.warn(DiagEvent.activeProjectVanished);
      return _adoptLoneProject();
    }
    // Assigned-but-revoked resolves fine and must still be dropped, or every
    // capture from here on is stamped for a refusal the worker cannot see
    // coming. Logged under its own event, because the cause is on the other
    // side of the wire from a vanished id.
    if (!row.assigned) {
      await _db.kvDelete(activeProjectKey);
      await _diag?.warn(DiagEvent.activeProjectUnassigned);
      return _adoptLoneProject();
    }
    return (id: row.id, name: row.name);
  }

  /// Stores the choice, or refuses it.
  ///
  /// Returns false when the project is not assigned-and-active. Validating here
  /// rather than trusting the caller because the switch sheet is built from a
  /// list that may be seconds stale, and an unvalidated write is how a worker
  /// selects a project they have just lost and spends a round capturing into it.
  Future<bool> setActive(Project project) async {
    final row = await (_db.select(_db.refProjects)
          ..where((t) => t.id.equals(project.id)))
        .getSingleOrNull();
    if (row == null || !row.active || !row.assigned) return false;
    await _db.kvPut(activeProjectKey, project.id);
    return true;
  }
}
