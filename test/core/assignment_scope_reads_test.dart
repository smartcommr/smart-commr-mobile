import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_commr/core/data/geo_repository.dart';
import 'package:smart_commr/core/data/project_repository.dart';
import 'package:smart_commr/core/db/app_database.dart';
import 'package:smart_commr/core/sync/sync_keys.dart';
import 'package:smart_commr/features/capture/data/reference_repository.dart';
import 'package:smart_commr/features/communities/data/community_repository.dart';
import 'package:smart_commr/features/schedule/data/dip_day_repository.dart';

/// Read-time scoping (contract §7.8).
///
/// The DIP schedule and the tracker are scoped where they are **read**, never
/// where they are applied, because they arrive on the inbox stream and the
/// inbox is deliberately absent from `PullService.refreshableStreams` — a row
/// deleted for being out of scope could never be re-fetched, so re-assigning a
/// worker would not bring their days back. Filtering is reversible; deleting is
/// not. Everything in this file exists to hold that line.
void main() {
  late AppDatabase db;
  late ProjectRepository projects;
  late DipDayRepository days;

  setUp(() {
    db = AppDatabase.forTesting();
    projects = ProjectRepository(db);
    days = DipDayRepository(db, projects);
  });

  tearDown(() => db.close());

  Future<void> assign(List<String> ids) => projects.applyAssigned(
        [for (final id in ids) {'id': id, 'name': 'Project $id'}],
      );

  Future<void> seedDay(String id, String? projectId, {int dayOffset = 7}) =>
      db.into(db.dipDays).insert(DipDaysCompanion.insert(
            id: id,
            teamId: 'TEAM-1',
            dayDate: DateTime.now().add(Duration(days: dayOffset)),
            settlement: 'Settlement $id',
            projectId: Value(projectId),
          ));

  group('DIP days', () {
    test('are all visible before any assignment set has arrived', () async {
      // The state every upgraded device is in until its first reference pull.
      // It has been told nothing, so it hides nothing.
      await seedDay('d1', 'p1');
      await seedDay('d2', 'p2');

      expect((await days.upcoming()).map((d) => d.id), ['d1', 'd2']);
      expect(await days.hasAnyDay(), isTrue);
    });

    test('are filtered once the assigned set is known', () async {
      await seedDay('d1', 'p1');
      await seedDay('d2', 'p2');
      await assign(['p1']);

      expect((await days.upcoming()).map((d) => d.id), ['d1']);
    });

    test('with no project stay visible — null is unresolved, not forbidden',
        () async {
      await seedDay('d1', null);
      await assign(['p1']);

      expect((await days.upcoming()).map((d) => d.id), ['d1']);
    });

    test('all reappear when the assignment comes back, with no network at all',
        () async {
      // The whole argument for filtering rather than deleting, in one test.
      await seedDay('d1', 'p1');
      await seedDay('d2', 'p2');

      await assign(['p1']);
      expect((await days.upcoming()), hasLength(1));

      await assign(['p1', 'p2']);
      expect((await days.upcoming()), hasLength(2),
          reason: 'a deleted day could never come back — the inbox is a delta '
              'stream and is not refreshable');
    });

    test('an empty assigned set hides nothing', () async {
      await seedDay('d1', 'p1');
      await assign(const []);

      expect((await days.upcoming()), hasLength(1));
      expect(await days.hasAnyDay(), isTrue);
    });

    test('hasAnyDay agrees with upcoming under every scope state', () async {
      // These two gate the same tiles. If they disagree the worker gets a tile
      // that opens onto an empty list, or no tile while the days are right
      // there (M-REP-004).
      await seedDay('d1', 'p2');

      for (final setUpScope in [
        () async {},
        () => assign(const []),
        () => assign(['p1']),
        () => assign(['p2']),
      ]) {
        await setUpScope();
        final upcoming = await days.upcoming();
        expect(await days.hasAnyDay(), upcoming.isNotEmpty,
            reason: 'the tile and the list must answer the same question');
      }
    });

    test('byId stays unscoped so a draft can still resolve its day', () async {
      // Half-finished work the worker cannot open is worse than work they can
      // finish and have refused with a reason.
      await seedDay('d1', 'p2');
      await assign(['p1']);

      expect(await days.upcoming(), isEmpty);
      expect((await days.byId('d1'))?.id, 'd1');
    });

    test('past() is scoped the same way as upcoming()', () async {
      await seedDay('old', 'p2', dayOffset: -7);
      await assign(['p1']);

      expect(await days.past(), isEmpty);
    });
  });

  group('the pickers that fell open', () {
    test('inProject(null) returns nothing, not everything', () async {
      // It used to return every community on the device. Harmless while every
      // community belonged to a project the worker held; a leak the moment
      // assignments arrived, because `projectId == null` is exactly the state a
      // worker lands in when theirs is revoked.
      final communities = CommunityRepository(db);
      await db.into(db.communities).insert(CommunitiesCompanion.insert(
            id: 'c1',
            projectId: 'p2',
            settlementName: 'Dawakin Kudu',
            payloadJson: '{}',
            syncState: 'synced',
            capturedAt: DateTime.utc(2026, 7, 1),
          ));

      expect(await communities.inProject(null), isEmpty);
      expect(await communities.inProject('p2'), hasLength(1));
    });

    test('the community picker with no project returns nothing', () async {
      final references = ReferenceRepository(db, GeoRepository(db), projects);
      // Approved (it carries a server id), so the only thing keeping it out of
      // the picker below is the missing project — which is what this pins.
      await db.into(db.communities).insert(CommunitiesCompanion.insert(
            id: 'c1',
            serverId: const Value('srv-c1'),
            projectId: 'p2',
            settlementName: 'Dawakin Kudu',
            payloadJson: '{}',
            syncState: 'synced',
            capturedAt: DateTime.utc(2026, 7, 1),
          ));

      expect(await references.optionsFor('community'), isEmpty);
      expect(await references.optionsFor('community', projectId: 'p2'),
          hasLength(1));
    });

    test('the community picker offers approved and pending communities', () async {
      // Phase 28: approved ones by server id, ones mapped here by client_uuid.
      // The server resolves a mob04's client_uuid since W-SYS-026 (§7.9), and
      // PushService holds the record back until that mob04 has gone. The full
      // rule set is pinned in reference_options_pending_community_test.dart.
      final references = ReferenceRepository(db, GeoRepository(db), projects);
      await db.into(db.communities).insert(CommunitiesCompanion.insert(
            id: 'approved-1',
            serverId: const Value('srv-1'),
            projectId: 'p1',
            settlementName: 'Approved',
            payloadJson: '{}',
            syncState: 'synced',
            capturedAt: DateTime.utc(2026, 8, 18),
          ));
      await db.into(db.communities).insert(CommunitiesCompanion.insert(
            id: 'just-mapped',
            projectId: 'p1',
            settlementName: 'Just mapped',
            payloadJson: '{}',
            syncState: 'queued',
            capturedAt: DateTime.utc(2026, 8, 18),
          ));

      final options = await references.optionsFor('community', projectId: 'p1');

      expect(options.map((o) => o.value), ['srv-1', 'just-mapped']);
    });

    test('the dip_day picker is scoped like the schedule', () async {
      final references = ReferenceRepository(db, GeoRepository(db), projects);
      await seedDay('d1', 'p2');

      expect(await references.optionsFor('dip_day'), hasLength(1));
      await assign(['p1']);
      expect(await references.optionsFor('dip_day'), isEmpty);
    });
  });

  test('the scope source key is what makes "unknown" representable', () async {
    // Guarding the distinction itself rather than a behaviour that depends on
    // it, because every behaviour above collapses if this one does.
    expect(await db.kvGet(SyncKeys.assignedProjectsSource), isNull);
    expect((await projects.scope()).isKnown, isFalse);

    await assign(const []);
    expect(await db.kvGet(SyncKeys.assignedProjectsSource), 'reference');
    expect((await projects.scope()).isKnown, isTrue);
    expect(await db.kvGet(SyncKeys.assignedProjectsSyncedAt), isNotNull);
  });
}
