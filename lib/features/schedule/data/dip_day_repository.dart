import 'dart:convert';

import '../../../core/data/project_repository.dart';
import '../../../core/db/app_database.dart';
import '../domain/dip_day_view.dart';

/// Reads the cached DIP schedule (M-MOB13-010).
///
/// Read-only by design: the plan is authored on the web and arrives over the
/// inbox stream (`dip_schedule`, contract §7.5). Nothing here writes — a device
/// that could edit a day would be editing a plan three other people signed off.
///
/// **Filtered by assignment, never by the chip.** The distinction is the whole
/// argument recorded in [upcoming] below, and it survives project scoping
/// intact: what is hidden here is a project this user does not hold at all, not
/// a project they merely have not selected. The scope is also the only filter
/// applied to this table — days are never *deleted* for being out of scope,
/// because the inbox is a delta stream and a deleted day never comes back.
class DipDayRepository {
  DipDayRepository(this._db, [this._projects]);

  final AppDatabase _db;

  /// Optional so the tests that only seed and read days need not wire one; a
  /// repository without it applies no scope, which is [AssignmentScope.unknown]
  /// and therefore hides nothing.
  final ProjectRepository? _projects;

  Future<AssignmentScope> _scope() async =>
      await _projects?.scope() ?? AssignmentScope.unknown;

  /// Every cached day in an assigned project, soonest first.
  ///
  /// **Not filtered by the active project.** Days arrive scoped to the
  /// device-user's geo/project assignments server-side, and a plan may carry no
  /// project id at all; filtering again here on the *chip's* current selection
  /// would hide tomorrow's work because somebody switched projects to look at
  /// something else. Phase 7 already paid for that mistake in a reference
  /// picker — an empty list reads exactly like data loss.
  ///
  /// Filtering on the *assigned set* is a different question and is applied:
  /// a day belonging to a project this user was removed from is not tomorrow's
  /// work. A day carrying no project stays visible, per [AssignmentScope].
  ///
  /// **Filtered to [ownerId]'s own days** when one is given (asked for
  /// 2026-09-19: *"a user should only see his daily plan, not the entire DIP
  /// plan for that day"*). One header carries a day per field user per date
  /// (contract §7.15), and the inbox delivers all of them because the scope is
  /// the team's; the narrowing to one person is therefore a read-time question,
  /// exactly like the assignment scope above, and for the same reason it is a
  /// filter and not a delete. What "own" means is [DipDayView.isOwnedBy], and
  /// a day naming nobody is nobody's — see the argument there, which is what
  /// a freshly created field user seeing the whole ward's round cost.
  Future<List<DipDayView>> upcoming({DateTime? from, String? ownerId}) async {
    final floor = _midnight(from ?? DateTime.now());
    final visible = await _visible(
      ownerId: ownerId,
      where: (row) => !_midnight(row.dayDate).isBefore(floor),
    )
      ..sort(_byDateThenSettlement);
    return [for (final row in visible) DipDayView.fromRow(row)];
  }

  /// Days already past, most recent first — the round a worker just finished.
  Future<List<DipDayView>> past({DateTime? before, String? ownerId}) async {
    final floor = _midnight(before ?? DateTime.now());
    final visible = await _visible(
      ownerId: ownerId,
      where: (row) => _midnight(row.dayDate).isBefore(floor),
    )
      ..sort((a, b) => _byDateThenSettlement(b, a));
    return [for (final row in visible) DipDayView.fromRow(row)];
  }

  /// The days on one calendar date — the schedule's date filter.
  ///
  /// Compared at local midnight, like the upcoming/past split, so a day stored
  /// at UTC midnight and a picker that hands back a local midnight agree on
  /// which date they mean. Scoped and owner-filtered like [upcoming].
  Future<List<DipDayView>> onDate(DateTime date, {String? ownerId}) async {
    final wanted = _midnight(date);
    final visible = await _visible(
      ownerId: ownerId,
      where: (row) => _midnight(row.dayDate) == wanted,
    )
      ..sort(_byDateThenSettlement);
    return [for (final row in visible) DipDayView.fromRow(row)];
  }

  /// The one predicate every schedule read shares: assignment scope, then the
  /// owner, then the caller's date test. Written once so the three lists
  /// cannot drift apart on what a worker is allowed to see.
  Future<List<DipDay>> _visible({
    required String? ownerId,
    required bool Function(DipDay row) where,
  }) async {
    final rows = await _db.select(_db.dipDays).get();
    final scope = await _scope();
    return [
      for (final row in rows)
        if (scope.visible(row.projectId) && where(row) && _owned(row, ownerId))
          row,
    ];
  }

  /// [DipDayView.isOwnedBy], asked of the raw row so the list is filtered
  /// before any view is built.
  static bool _owned(DipDay row, String? ownerId) =>
      DipDayView.payloadIsOwnedBy(decodeMap(row.payloadJson), ownerId);

  /// One cached day by id — what REP-07 reads once the worker has picked it.
  ///
  /// Nullable rather than throwing: a day can be revoked by the plan's author and
  /// disappear on the next inbox pull while a draft still names it. A tally that
  /// crashed on open would be worse than one that shows no plan context.
  ///
  /// **Deliberately unscoped**, unlike every other read here. A draft that names
  /// a day must still resolve it, whatever has happened to the assignment since
  /// — half-finished work the worker can no longer open is worse than work they
  /// can finish and have refused with a reason.
  Future<DipDayView?> byId(String id) async {
    final row = await (_db.select(_db.dipDays)
          ..where((t) => t.id.equals(id))
          ..limit(1))
        .getSingleOrNull();
    return row == null ? null : DipDayView.fromRow(row);
  }

  /// Whether any day this worker can open is cached — the context gate
  /// REP-06/07 read (M-REP-004, Phase 10). Deliberately a question about *any*
  /// day rather than today's: a tally is captured the evening after a long day,
  /// and a tile that vanished at midnight would take the record with it.
  ///
  /// **Filtered identically to [upcoming], and it has to be.** This gates
  /// whether the REP-06/07 tiles appear at all; if the two disagree the worker
  /// gets a tile that opens onto an empty day picker, or no tile while their
  /// days are sitting right there. So it runs the one shared predicate —
  /// [_visible] with no date test — rather than a rule of its own. It used to
  /// keep a cheap `COUNT(*)` for the unscoped case and ask only about the
  /// assignment scope; both are gone, because owner is now part of the answer
  /// and a handset holds a round's worth of days, not a table worth optimising.
  Future<bool> hasAnyDay({String? ownerId}) async =>
      (await _visible(ownerId: ownerId, where: (_) => true)).isNotEmpty;

  static DateTime _midnight(DateTime value) {
    final local = value.toLocal();
    return DateTime(local.year, local.month, local.day);
  }

  static int _byDateThenSettlement(DipDay a, DipDay b) {
    final byDate = a.dayDate.compareTo(b.dayDate);
    if (byDate != 0) return byDate;
    return a.settlement.toLowerCase().compareTo(b.settlement.toLowerCase());
  }
}

/// Resolves the geo names a day is read against.
///
/// The inbox delivers state/LGA/ward as refdata **UUIDs**, so the names come
/// from the reference mirror the device already holds. A day whose ward has not
/// synced shows no ward line rather than a raw uuid.
class DipGeoNames {
  const DipGeoNames(this._db);

  final AppDatabase _db;

  Future<String?> wardName(String? wardId) async {
    if (wardId == null || wardId.isEmpty) return null;
    final row = await (_db.select(_db.refWards)
          ..where((t) => t.id.equals(wardId))
          ..limit(1))
        .getSingleOrNull();
    return row?.name;
  }
}

/// Decoded JSON helper shared by the view model — kept here so the domain type
/// stays free of `dart:convert` and can be constructed in a test from literals.
Map<String, dynamic> decodeMap(String? source) {
  if (source == null || source.isEmpty) return const {};
  final decoded = jsonDecode(source);
  return decoded is Map<String, dynamic> ? decoded : const {};
}
