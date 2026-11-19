import 'package:drift/drift.dart';

import '../../../core/constants/submission_state.dart';
import '../../../core/data/geo_repository.dart';
import '../../../core/data/project_repository.dart';
import '../../../core/db/app_database.dart';
import '../../../core/widgets/fields/picker_row.dart';
import '../../auth/data/auth_repository.dart';
import '../../schedule/data/dip_day_repository.dart' show decodeMap;
import '../../schedule/domain/dip_day_view.dart';

/// Offline reads for `reference` fields (rendering contract §5).
///
/// A reference answer stores an **entity id/code**, never a name, so the
/// picker resolves names for display and back again on resume. Only entities
/// the device mirrors are servable ([kMirroredEntities]); the rest render as
/// honest "available soon" tiles until their owning phase brings the mirror.
class ReferenceRepository {
  ReferenceRepository(this._db, this._geo, [this._projects]);

  final AppDatabase _db;
  final GeoRepository _geo;

  /// Optional, and absent means [AssignmentScope.unknown], which hides nothing.
  /// Only [_dipDays] consults it — the community picker is already narrowed by
  /// the caller's project.
  final ProjectRepository? _projects;

  /// The geo mirrors, for the folded cascading picker (which reads all four
  /// levels itself rather than one entity at a time).
  GeoRepository get geo => _geo;

  /// Options for one entity, filtered by the parent answer where the
  /// contract declares a `parent_field` cascade.
  Future<List<PickOption>> optionsFor(
    String? entity, {
    String? parentCode,
    String? projectId,

    /// For `entity: submission` — which tool's captures to offer.
    String? tool,

    /// For `entity: community` — appended to the name of a community mapped on
    /// this device and not yet approved, e.g. " (pending review)". Localized by
    /// the caller; this repository has no BuildContext.
    String pendingSuffix = '',
  }) async {
    switch (entity) {
      case 'submission':
        return _submissions(tool, projectId);
      case 'dip_day':
        return _dipDays();
      case 'dip':
        return _dipPlans(projectId);
      case 'state':
        return _asOptions(_geo.states());
      case 'lga':
        return parentCode == null
            ? const []
            : _asOptions(_geo.lgasOf(parentCode));
      case 'ward':
        return parentCode == null
            ? const []
            : _asOptions(_geo.wardsOf(parentCode));
      case 'settlement':
        return parentCode == null
            ? const []
            : _asOptions(_geo.settlementsOf(parentCode));
      case 'community':
        // Project-scoped: a worker only ever picks from their own project's
        // communities (M-SYS-010) — plus any they mapped with no project
        // active, for the reason spelled out in [_submissions]. Server-pulled
        // communities always carry a project, so this only ever admits the
        // device's own captures.
        //
        // A null project returns nothing rather than everything. It used to
        // fall open, which mattered the moment assignments arrived: no project
        // selected is the state a worker lands in when theirs is revoked, and
        // the wildcard handed them a picker containing the communities of the
        // project they had just lost.
        if (projectId == null) return const [];
        // Approved communities **and** the ones mapped on this device that are
        // queued, sent or under review (W-SYS-026, sync contract §7.9).
        //
        // This used to be approved-only, because the server once filed
        // `community` straight into a foreign key and a capture naming an
        // unapproved community came back UNKNOWN_REFERENCE forever. That stopped
        // being true: `resolve_deferred_community` now accepts a record naming a
        // mob04's client_uuid, and `backfill_deferred_communities` links it the
        // moment the community is approved. Hiding the community made a worker
        // stop mid-visit — map it, then wait days to assess it.
        //
        // The one condition the server keeps is ordering: it must have seen the
        // mob04 before the record that names it. PushService holds a dependent
        // back until its community has gone (see `_heldForCommunity`).
        //
        // A community the web sent back for a fix is not offered: its client_uuid
        // will be replaced by the fix's, and records naming the old one would be
        // left unlinked.
        final rows = await (_db.select(_db.communities)
              ..where((t) =>
                  (t.projectId.equals(projectId) | t.projectId.isNull()) &
                  (t.serverId.isNotNull() |
                      t.syncState.isNotIn([
                        SubmissionState.needsAttention.name,
                        SubmissionState.superseded.name,
                      ])))
              ..orderBy([(t) => OrderingTerm.asc(t.settlementName)]))
            .get();
        return [
          for (final row in rows)
            row.serverId != null
                // Approved: the server's id, which is a foreign key there.
                ? (value: row.serverId!, name: row.settlementName)
                // Mapped here: the client_uuid, which the server resolves.
                : (value: row.id, name: '${row.settlementName}$pendingSuffix'),
        ];
      default:
        return const [];
    }
  }

  /// Approved DIP days this device holds, soonest first (M-REP-001).
  ///
  /// **Not filtered to today, and not filtered by project.** A tally is filled in
  /// the evening after a long day — sometimes the next morning, on a device that
  /// has been offline since — so offering only today's day would hide the record
  /// a worker is trying to file. The schedule's own list makes the same choice for
  /// the same reason (`DipDayRepository.upcoming`).
  ///
  /// Every cached day is an approved one: `DIPService.inbox_payload` filters
  /// `status=APPROVED` server-side, so there is no local flag to check and adding
  /// one would gate on a field the server never sends.
  ///
  /// Labelled by date and settlement together, because a round visits several
  /// settlements and a worker picking a date alone would be guessing. The date is
  /// ISO, reusing this file's own [_shortDate] — `intl` has no Hausa symbols, so
  /// a spelled-out month would be English in a Hausa UI.
  /// It **is** filtered by the assigned set, which is a different question from
  /// the two above: not "which project is selected" but "which projects does
  /// this user hold at all". Same predicate as `DipDayRepository`, so the
  /// picker and the schedule cannot offer different days.
  ///
  /// And **by owner**, for the same reason and out of the same shared rule
  /// ([DipDayView.payloadIsOwnedBy]). This lagged the schedule by a phase and
  /// the gap was the whole point of the rule: My Schedule showed a worker only
  /// their own days while this picker — the one REP-06/07 asks "which day are
  /// you reporting on?" — still offered the entire team's, by name. Two
  /// surfaces over one table have to answer "which days are mine" identically
  /// or the narrower one is decoration.
  Future<List<PickOption>> _dipDays() async {
    final rows = await (_db.select(_db.dipDays)
          ..orderBy([(t) => OrderingTerm.asc(t.dayDate)]))
        .get();
    final scope = await _projects?.scope() ?? AssignmentScope.unknown;
    final me = await AuthRepository.idOf(_db);
    return [
      for (final row in rows)
        if (scope.visible(row.projectId) &&
            DipDayView.payloadIsOwnedBy(decodeMap(row.payloadJson), me))
          (value: row.id, name: _dayLabel(row)),
    ];
  }

  /// The one place a day's label is written, so the picker and a resumed draft
  /// cannot drift into showing two different things for one answer. Carries the
  /// owner's name when a field user filed the day, because a plan holds a day
  /// per person per date and two "05 Oct · Kofar Mata" entries are otherwise
  /// indistinguishable (M-MOB13-020).
  ///
  /// The name survives the owner filter above, which only ever offers a worker
  /// their own days: [nameFor] shares this label and is deliberately *not*
  /// filtered, so a draft resumed after the plan was reassigned still resolves
  /// its day — and there the name is the only thing explaining whose it is.
  static String _dayLabel(DipDay row) {
    final base = '${_shortDate(row.dayDate)} · ${row.settlement}';
    final owner = DipDayView.capturedByName(decodeMap(row.payloadJson));
    return owner == null ? base : '$base · $owner';
  }

  /// DIP headers for the MOB-13 day plan (M-MOB13-020) — every status, because
  /// the team files its days *before* the supervisor can approve the plan.
  ///
  /// Narrowed to the active project, unlike [_dipDays]: this tool is
  /// `projectScoped`, the capture is stamped with that project, and a day filed
  /// against another project's plan would be refused at push. A header carrying
  /// no project is offered regardless, per [AssignmentScope]. Newest round first.
  Future<List<PickOption>> _dipPlans(String? projectId) async {
    final rows = await (_db.select(_db.dipPlans)
          ..orderBy([
            (t) => OrderingTerm.desc(t.year),
            (t) => OrderingTerm.asc(t.teamCode),
          ]))
        .get();
    final scope = await _projects?.scope() ?? AssignmentScope.unknown;
    return [
      for (final row in rows)
        if (scope.visible(row.projectId) &&
            (projectId == null ||
                row.projectId == null ||
                row.projectId == projectId))
          (value: row.id, name: _planLabel(row)),
    ];
  }

  /// "IPD 2026 · T-04 · Kabuga", with the status appended while the supervisor
  /// has not signed the plan — a worker should know they are filing against a
  /// draft, and the status is a fact the header carries for exactly that.
  static String _planLabel(DipPlan row) {
    final round = switch (row.roundType) {
      'mop_up' => 'Mop-up',
      final other => other.toUpperCase(),
    };
    final place = row.wardName.isNotEmpty ? row.wardName : row.lgaName;
    final parts = [
      '$round ${row.year}',
      if (row.teamCode.isNotEmpty) row.teamCode,
      if (place.isNotEmpty) place,
    ];
    final label = parts.join(' · ');
    return row.status == 'approved' ? label : '$label (${row.status})';
  }

  /// Captures made on this device with one tool, newest first (M-MOB10-010).
  ///
  /// The stored value is the submission's **client_uuid**, never its server id,
  /// even when the record has already been accepted: the server remaps a
  /// client_uuid on ingest (M-DATA-004) but cannot resolve a server id the
  /// device does not have yet, and the whole point is that a worker can
  /// prioritize an assessment they captured an hour ago with no signal since
  /// (FR-M-011's alternate flow).
  ///
  /// Drafts are excluded. Offering a half-filled assessment as the source of a
  /// prioritization would link to a record whose answers are still changing —
  /// and whose scores, therefore, are not yet the ones being prioritized.
  Future<List<PickOption>> _submissions(String? tool, String? projectId) async {
    if (tool == null || tool.isEmpty) return const [];

    final rows = await (_db.select(_db.submissions)
          ..where((t) =>
              t.toolCode.equals(tool) &
              t.state.isNotValue(SubmissionState.draft.name) &
              // Project-scoped, but a capture with NO project still belongs to
              // the worker who made it. A submission is stamped with whatever
              // project was active when its draft was created, and that can be
              // none — observed on device 2026-07-29, where an assessment
              // captured while the project chip read "No project selected" then
              // vanished from this picker the moment a project was chosen. A
              // strict equality hid the very case the client_uuid link exists
              // for: prioritizing an assessment captured offline minutes ago.
              // Null is not *another* project's data, so including it leaks
              // nothing (M-SYS-010 is about cross-project isolation).
              (projectId == null
                  ? const Constant(true)
                  : t.projectId.equals(projectId) | t.projectId.isNull()))
          // `seq` and not `capturedAt`: the device clock is untrusted, the
          // per-device sequence is the ordering signal (SAD §7.1).
          ..orderBy([(t) => OrderingTerm.desc(t.seq)]))
        .get();

    final names = <String, String?>{};
    return [
      for (final row in rows)
        (
          value: row.id,
          name: await _submissionLabel(row, names),
        ),
    ];
  }

  /// How one capture reads in a picker: the community it was made in, and when.
  ///
  /// The community name is what a worker recognises — a client_uuid is not, and
  /// neither is a tool code they already chose. [cache] avoids a query per row
  /// when several assessments share a community, which is the common case.
  Future<String> _submissionLabel(
    Submission row,
    Map<String, String?> cache,
  ) async {
    final communityId = row.communityId;
    if (communityId != null && communityId.isNotEmpty) {
      final name = cache.containsKey(communityId)
          ? cache[communityId]
          : cache[communityId] = await nameFor('community', communityId);
      if (name != null) return '$name · ${_shortDate(row.capturedAt)}';
    }
    // A capture whose community never got stamped still has to be pickable —
    // every pre-Phase-6 record on a handset is in exactly that state.
    return _shortDate(row.capturedAt);
  }

  /// ISO-8601 date, which needs no locale and no `DateFormat` — the one call
  /// that throws for Hausa (`intl` has no `ha` symbols; see AppDates).
  static String _shortDate(DateTime when) =>
      when.toIso8601String().substring(0, 10);

  /// Geo rows offered as picker options — the value is the entity id the
  /// answer stores, empty for a settlement added in the field.
  static Future<List<PickOption>> _asOptions(Future<List<GeoOption>> rows) async =>
      [for (final r in await rows) (value: r.id, name: r.name)];

  /// Display name for a stored code, or null when the mirror does not know
  /// it (a reference synced after the answer, say) — the row then shows the
  /// raw code rather than an empty field.
  Future<String?> nameFor(String? entity, String code) async {
    switch (entity) {
      case 'state':
        return (await _geo.stateByRef(code))?.name;
      case 'lga':
        return (await _geo.lgaByRef(code))?.name;
      case 'ward':
        return (await _geo.wardByRef(code))?.name;
      case 'settlement':
        return (await _geo.settlementByRef(code))?.name;
      case 'community':
        final row = await (_db.select(_db.communities)
              ..where((t) => t.id.equals(code) | t.serverId.equals(code))
              ..limit(1))
            .getSingleOrNull();
        return row?.settlementName;
      case 'dip_day':
        // Resolved the same way the picker labels it, or a reopened tally shows
        // the day as a raw UUID. Found on a handset: the picker offered
        // "2026-03-02 · Demo Settlement 1" and the resumed draft showed
        // `019fb07f-4b31-…`, because adding an entity to [optionsFor] without
        // adding it here fails only on resume — which no widget test in this repo
        // exercised, and no first run ever reaches.
        final day = await (_db.select(_db.dipDays)
              ..where((t) => t.id.equals(code))
              ..limit(1))
            .getSingleOrNull();
        return day == null ? null : _dayLabel(day);
      case 'dip':
        final plan = await (_db.select(_db.dipPlans)
              ..where((t) => t.id.equals(code))
              ..limit(1))
            .getSingleOrNull();
        return plan == null ? null : _planLabel(plan);
      case 'submission':
        final row = await (_db.select(_db.submissions)
              ..where((t) => t.id.equals(code))
              ..limit(1))
            .getSingleOrNull();
        return row == null ? null : await _submissionLabel(row, {});
      default:
        return null;
    }
  }
}
