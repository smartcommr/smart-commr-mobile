import 'dart:convert';

import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_commr/core/constants/submission_state.dart';
import 'package:smart_commr/core/data/project_repository.dart';
import 'package:smart_commr/core/db/app_database.dart';
import 'package:smart_commr/core/services/device_identity_service.dart';
import 'package:smart_commr/core/sync/push_service.dart';
import 'package:smart_commr/features/tracker/data/tracker_row_repository.dart';
import 'package:smart_commr/features/tracker/domain/tracker_kind.dart';
import 'package:smart_commr/features/tracker/domain/tracker_row_view.dart';

/// MON-01's row deltas (M-MON01-020/030) — the behaviour class this app had not
/// met before.
///
/// Every other tool captures once and sends for review. A tracker row is a live
/// document edited repeatedly, so what travels is a delta under optimistic
/// concurrency, and the interesting questions are all about *bases*: which one a
/// delta is computed against, what happens when the server's has moved, and what
/// must never be merged silently.
void main() {
  late AppDatabase db;
  late TrackerRowRepository repo;

  setUp(() {
    db = AppDatabase.forTesting();
    repo = TrackerRowRepository(db, DeviceIdentityService(db),
        ProjectRepository(db), TrackerKindConfig.implementation);
  });

  tearDown(() => db.close());

  communityScopingGroup();

  Future<void> seedRow({
    String rowId = 'row-1',
    String? trackerId = 'tracker-1',
    int version = 3,
    Map<String, dynamic> fields = const {
      'row_id': 'row-1',
      'row_version': 3,
      'activity': 'Community dialogue',
      'status': 'planned',
      'responsible': 'Amina Bello',
      'comments': '',
      'start_date': '',
      'end_date': '',
    },
  }) async {
    await db.into(db.communities).insert(CommunitiesCompanion.insert(
          id: 'comm-1',
          projectId: 'proj-1',
          settlementName: 'Dawakin Kudu',
          payloadJson: '{}',
          syncState: SubmissionState.synced.name,
          capturedAt: DateTime(2026, 8, 1),
        ));
    await db.into(db.trackerRows).insert(TrackerRowsCompanion.insert(
          rowId: rowId,
          communityId: 'comm-1',
          rowVersion: version,
          fieldsJson: jsonEncode(fields),
          updatedAt: DateTime(2026, 8, 1),
          trackerId: Value(trackerId),
        ));
  }

  Map<String, dynamic> payloadOf(Submission s) =>
      jsonDecode(s.payloadJson) as Map<String, dynamic>;

  // ------------------------------------------------------------------ delta --

  test('a saved update becomes a four-key delta carrying only what changed',
      () async {
    await seedRow();

    final queued = await repo.saveDelta('row-1', {
      'status': 'ongoing',
      'comments': 'Started with the ward head',
      'start_date': '',
      'end_date': '',
    });

    expect(queued, isTrue);
    final carrier = await db.select(db.submissions).getSingle();
    expect(carrier.toolCode, 'mon01_row_update');
    expect(carrier.state, SubmissionState.queued.name);
    // Stamped so the record lands in a scoped queue, as every tool has since
    // Phase 6.
    expect(carrier.communityId, 'comm-1');

    final payload = payloadOf(carrier);
    // Exactly the four keys the schema pins. It is
    // `additionalProperties: false`, so a fifth is a hard rejection.
    expect(payload.keys.toSet(), {'tracker', 'row_id', 'row_version', 'changes'});
    expect(payload['tracker'], 'tracker-1');
    expect(payload['row_version'], 3);
    // Only the columns that actually moved — the two untouched dates are not
    // in the delta, so the delta cannot blank a value somebody else set.
    expect((payload['changes'] as Map).keys.toSet(), {'status', 'comments'});
    expect(payload['changes']['status'], 'ongoing');

    // And it is in the outbox, in line.
    expect(await db.select(db.outboxEntries).getSingle(),
        isA<OutboxEntry>().having((e) => e.submissionId, 'carrier', carrier.id));
  });

  test('an update that changes nothing queues nothing', () async {
    await seedRow();

    // The worker opened the sheet, looked, and closed it.
    final queued = await repo.saveDelta('row-1', {
      'status': 'planned',
      'comments': '',
      'start_date': '',
      'end_date': '',
    });

    expect(queued, isFalse);
    // An empty delta is not harmless: the server would accept it and bump
    // `row_version`, stealing the base out from under somebody else's pending
    // edit for no reason at all.
    expect(await db.select(db.submissions).get(), isEmpty);
    expect(await db.select(db.outboxEntries).get(), isEmpty);
  });

  test('the base stays the server’s copy, and the edit rides alongside it',
      () async {
    await seedRow();
    await repo.saveDelta('row-1', {'status': 'ongoing'});

    final row = await db.select(db.trackerRows).getSingle();
    // Not folded together. The base is what `row_version` refers to, and
    // overwriting it would destroy the ability to re-apply onto a refreshed row.
    expect(jsonDecode(row.fieldsJson)['status'], 'planned');
    expect(jsonDecode(row.pendingDeltaJson!)['status'], 'ongoing');
    expect(row.rowVersion, 3);

    // What the worker sees is the two composed.
    final view = (await repo.rows()).single;
    expect(view.status, 'ongoing');
    expect(view.hasPending, isTrue);
  });

  test('a second edit before the first has synced carries both changes',
      () async {
    await seedRow();
    await repo.saveDelta('row-1', {'status': 'ongoing'});
    await repo.saveDelta('row-1', {'status': 'ongoing', 'comments': 'and a note'});

    // One carrier, not two: the superseded one would never succeed against a
    // row_version the server has already moved past.
    final carriers = await db.select(db.submissions).get();
    expect(carriers, hasLength(1));
    final changes = payloadOf(carriers.single)['changes'] as Map;
    // Both, because the delta is always relative to the base — computing it
    // against `effective` would send only the newest change and silently drop
    // the first.
    expect(changes.keys.toSet(), {'status', 'comments'});
  });

  test('a row with no tracker id refuses rather than sending a droppable delta',
      () async {
    await seedRow(trackerId: null);

    expect(await repo.saveDelta('row-1', {'status': 'ongoing'}), isFalse);
    expect(await db.select(db.submissions).get(), isEmpty);
  });

  test('only the four columns M-MON01-020 names can move', () async {
    await seedRow();

    await repo.saveDelta('row-1', {
      'status': 'ongoing',
      // Planning columns. The server would accept these — they are in its
      // EDITABLE_COLUMNS — which is exactly why the device has to be the one to
      // refuse: one worker rewriting the activity would redefine what everybody
      // else is reporting against.
      'activity': 'Something else entirely',
      'objective': 'Rewritten',
      'responsible': 'Me now',
    });

    final changes = payloadOf(await db.select(db.submissions).getSingle())['changes'] as Map;
    expect(changes.keys.toSet(), {'status'});
  });

  // ------------------------------------------------------------ reconcile ----

  test('an accepted delta folds into the base and steps the version', () async {
    await seedRow();
    await repo.saveDelta('row-1', {'status': 'ongoing', 'comments': 'started'});
    final carrier = await db.select(db.submissions).getSingle();

    // What PushService does on `accepted`. A delta is auto-approved server-side,
    // so it produces **no inbox outcome** — the batch response is the only
    // signal there will ever be, which is why this is reconciled on read.
    await (db.update(db.submissions)..where((t) => t.id.equals(carrier.id)))
        .write(SubmissionsCompanion(state: Value(SubmissionState.synced.name)));

    final view = (await repo.rows()).single;
    expect(view.hasPending, isFalse);
    expect(view.status, 'ongoing');
    expect(view.rowVersion, 4);
    final row = await db.select(db.trackerRows).getSingle();
    expect(row.pendingSubmissionId, isNull);
    expect(jsonDecode(row.fieldsJson)['comments'], 'started');
  });

  test('a stale rejection shows the refreshed row and keeps the worker’s change',
      () async {
    await seedRow();
    await repo.saveDelta('row-1', {'status': 'ongoing', 'comments': 'mine'});
    final carrier = await db.select(db.submissions).getSingle();

    // Verbatim what the server sends: `errors[0].error_code` plus
    // `current_row`. Note the shape — a delta rejection has no `code`/`path`/
    // `message`, unlike a REP-06/07 cross-check in the same `errors[]` array.
    await (db.update(db.submissions)..where((t) => t.id.equals(carrier.id)))
        .write(SubmissionsCompanion(
      state: Value(SubmissionState.needsAttention.name),
      attentionCode: const Value(PushService.reasonCodeIngestRejected),
      attentionReason: const Value(
          'This row was updated by someone else. Review the current values and re-apply your change.'),
      attentionDetailJson: Value(jsonEncode([
        {
          'error_code': 'STALE_ROW_VERSION',
          'current_row': {
            'row_id': 'row-1',
            'row_version': 4,
            'activity': 'Community dialogue',
            'status': 'completed',
            'responsible': 'Amina Bello',
            'comments': 'closed it off',
          },
        }
      ])),
    ));

    final view = (await repo.rows()).single;

    expect(view.needsReapply, isTrue);
    // The server's row is adopted as the new base — M-MON01-030's "refreshed
    // row shown" — so the worker decides against what is actually there.
    expect(view.rowVersion, 4);
    expect(view.base['status'], 'completed');
    expect(view.staleServerRow!['comments'], 'closed it off');
    // Their own change survives, unmerged. A silent merge is the one thing the
    // requirement forbids.
    expect(view.pending['status'], 'ongoing');
    expect(view.pending['comments'], 'mine');
  });

  test('re-applying after a stale rejection sends against the new version',
      () async {
    await seedRow();
    await repo.saveDelta('row-1', {'status': 'ongoing'});
    final first = await db.select(db.submissions).getSingle();
    await (db.update(db.submissions)..where((t) => t.id.equals(first.id)))
        .write(SubmissionsCompanion(
      state: Value(SubmissionState.needsAttention.name),
      attentionDetailJson: Value(jsonEncode([
        {
          'error_code': 'STALE_ROW_VERSION',
          'current_row': {'row_id': 'row-1', 'row_version': 4, 'status': 'completed'},
        }
      ])),
    ));
    await repo.rows(); // adopts the refreshed base

    await repo.saveDelta('row-1', {'status': 'ongoing'});

    // The failed carrier is gone rather than stranded. The server rolled it back
    // entirely, so no record of it exists anywhere — leaving it would put a
    // permanent "could not be sent" in My Work for something that does not exist,
    // and the worker's change is carried into the new delta regardless.
    final carriers = await db.select(db.submissions).get();
    expect(carriers, hasLength(1));
    expect(carriers.single.id, isNot(first.id));
    expect(payloadOf(carriers.single)['row_version'], 4);
    expect(await db.select(db.outboxEntries).get(), hasLength(1));
  });

  test('discarding an unsent change leaves the server’s row alone', () async {
    await seedRow();
    await repo.saveDelta('row-1', {'status': 'ongoing'});

    await repo.discardPending('row-1');

    expect(await db.select(db.submissions).get(), isEmpty);
    expect(await db.select(db.outboxEntries).get(), isEmpty);
    final view = (await repo.rows()).single;
    expect(view.hasPending, isFalse);
    expect(view.status, 'planned');
  });

  // --------------------------------------------------------------- filter ----

  test('the "mine" match is loose on purpose, and never hides a row', () async {
    const row = TrackerRowView(
      rowId: 'r',
      trackerId: 't',
      communityId: 'c',
      rowVersion: 1,
      base: {'responsible': 'Amina Bello and the ward team'},
    );

    expect(row.isResponsible('Amina Bello'), isTrue);
    // A tracker that says only "Amina" for "Amina Bello" is the common case.
    expect(row.isResponsible('Amina'), isTrue);
    expect(row.isResponsible('amina bello'), isTrue);
    expect(row.isResponsible('Musa Sani'), isFalse);
    // No name to match on is not a match — but the filter is opt-in, so the row
    // is still listed by default. `responsible` is free text with no user
    // reference and there is no Team model, so a guess must never be the thing
    // that decides whether somebody can see their own work.
    expect(row.isResponsible(null), isFalse);
    expect(row.isResponsible(''), isFalse);
  });

  test('rows needing a person come first', () async {
    await seedRow();
    await db.into(db.trackerRows).insert(TrackerRowsCompanion.insert(
          rowId: 'row-2',
          communityId: 'comm-1',
          rowVersion: 1,
          fieldsJson: jsonEncode({'activity': 'Aaa first alphabetically'}),
          updatedAt: DateTime(2026, 8, 1),
          trackerId: const Value('tracker-1'),
        ));
    await repo.saveDelta('row-1', {'status': 'ongoing'});

    final views = await repo.rows();
    // 'Community dialogue' sorts after 'Aaa…', but it is the one with work
    // outstanding, so it leads.
    expect(views.first.rowId, 'row-1');
  });

  // --------------------------------------------------- assignment scoping --

  group('assignment scoping', () {
    Future<void> assign(List<String> ids) => ProjectRepository(db).applyAssigned(
          [for (final id in ids) {'id': id, 'name': 'Project $id'}],
        );

    test('a row keeps showing while its project is unknown', () async {
      // Null projectId means the community was not in the mirror when the
      // inbox arrived — which happens routinely: the background path pulls the
      // inbox without pulling communities, and pullCommunities swallows a
      // per-project failure with `continue`. Treating that as "unassigned"
      // would empty the Implementation Plan over one transient 500.
      await seedRow();
      await assign(['proj-2']);

      expect(await repo.rows(), hasLength(1));
    });

    test('a row for an unassigned project is hidden, not deleted', () async {
      await seedRow();
      await (db.update(db.trackerRows))
          .write(const TrackerRowsCompanion(projectId: Value('proj-1')));
      await assign(['proj-2']);

      expect(await repo.rows(), isEmpty);
      expect(await db.select(db.trackerRows).get(), hasLength(1),
          reason: 'the inbox is a delta stream — a deleted row never returns');

      // And it comes straight back when the assignment does.
      await assign(['proj-1', 'proj-2']);
      expect(await repo.rows(), hasLength(1));
    });

    test('a row with an unsent delta stays visible whatever the scope says',
        () async {
      // Otherwise it vanishes from the Implementation Plan while its carrier is still in
      // the outbox and its entry is still in My Work — work the app is actively
      // trying to send, that the worker can no longer see.
      await seedRow();
      await repo.saveDelta('row-1', {
        'status': 'ongoing',
        'comments': '',
        'start_date': '',
        'end_date': '',
      });
      await (db.update(db.trackerRows))
          .write(const TrackerRowsCompanion(projectId: Value('proj-1')));
      await assign(['proj-2']);

      expect(await repo.rows(), hasLength(1));
    });

    test('a delta is stamped with the ROW\'s project, not the chip\'s',
        () async {
      // A worker reading a row from project A with project B on the chip was
      // queueing a delta labelled B: a record about A's community, filed
      // against B.
      await seedRow();
      await (db.update(db.trackerRows))
          .write(const TrackerRowsCompanion(projectId: Value('proj-1')));
      await db.into(db.refProjects).insert(
          RefProjectsCompanion.insert(id: 'proj-2', name: 'Elsewhere'));
      await ProjectRepository(db).setActive((id: 'proj-2', name: 'Elsewhere'));

      final queued = await repo.saveDelta('row-1', {
        'status': 'ongoing',
        'comments': '',
        'start_date': '',
        'end_date': '',
      });
      expect(queued, isTrue);

      final submission = await db.select(db.submissions).getSingle();
      expect(submission.projectId, 'proj-1');
    });
  });

  // ------------------------------------------------------- the two kinds apart --

  /// The load-bearing group of phase 18. One mirror table now holds both living
  /// trackers, so every read in the repository has to filter on the kind — and a read
  /// that forgets does not throw. It shows MON-03's activities inside the
  /// Implementation Plan, correctly titled and status-chipped (`activity` and `status`
  /// exist on both kinds, so nothing looks wrong), inflates the community counts, and
  /// on edit pushes a `mon01_row_update` against a `TransitionTracker` uuid — a
  /// `NOT_FOUND` the worker cannot act on and whose reason is untrue.
  group('kind isolation', () {
    late TrackerRowRepository transitionRepo;

    setUp(() {
      transitionRepo = TrackerRowRepository(db, DeviceIdentityService(db),
          ProjectRepository(db), TrackerKindConfig.transition);
    });

    /// One row of each kind on the same community, which is the real arrangement: a
    /// community with both an Action Plan and a Transition Road Map.
    Future<void> seedBothKinds() async {
      await seedRow();
      await db.into(db.trackerRows).insert(TrackerRowsCompanion.insert(
            rowId: 'trow-1',
            communityId: 'comm-1',
            rowVersion: 1,
            trackerKind: const Value('transition'),
            trackerId: const Value('ttracker-1'),
            fieldsJson: jsonEncode({
              'row_id': 'trow-1',
              'row_version': 1,
              'activity': 'Hand over the register',
              'status': 'planned',
              'responsible': 'Ward head',
              'timeline': '2026-09',
              'activity_date': '',
              'follow_up_action': '',
            }),
            updatedAt: DateTime(2026, 8, 1),
          ));
    }

    test("neither list ever shows the other kind's row", () async {
      await seedBothKinds();

      final mon01 = await repo.rows();
      final mon03 = await transitionRepo.rows();

      expect(mon01.map((r) => r.rowId), ['row-1']);
      expect(mon03.map((r) => r.rowId), ['trow-1']);
    });

    test('the community counts count only their own kind', () async {
      await seedBothKinds();

      // Both kinds sit on comm-1, so a missing predicate would read 2 here and the
      // community card would promise activities the list cannot show.
      expect(await repo.countIn('comm-1'), 1);
      expect(await transitionRepo.countIn('comm-1'), 1);
    });

    test('a transition delta rides mon03_row_update, against its own tracker',
        () async {
      await seedBothKinds();

      final queued = await transitionRepo.saveDelta('trow-1', {
        'status': 'ongoing',
        'activity_date': '2026-09-14',
        'follow_up_action': 'Register copied for the WDC',
      });

      expect(queued, isTrue);
      final carrier = await db.select(db.submissions).getSingle();
      expect(carrier.toolCode, 'mon03_row_update');
      final payload = payloadOf(carrier);
      expect(payload['tracker'], 'ttracker-1');
      expect(payload['row_id'], 'trow-1');
      // The tool code and the tracker uuid have to agree: the two server handlers
      // deliberately refuse each other's ids, so a mismatch is a NOT_FOUND the
      // worker cannot act on.
      expect((payload['changes'] as Map).keys.toSet(),
          {'status', 'activity_date', 'follow_up_action'});
    });

    test('a transition repo will not touch a MON-01 row it can see in the table',
        () async {
      await seedBothKinds();

      // `row-1` exists — same table, one row over. The guard is the kind, not
      // existence, which is the distinction a bare `rowId` lookup would miss.
      expect(
          await transitionRepo.saveDelta('row-1', {'status': 'ongoing'}), isFalse);
      expect(await db.select(db.submissions).get(), isEmpty);
    });
  });
}

/// A community has two ids, and a tracker row only ever carries one of them.
///
/// `communities.id` is `mine?.id ?? serverId` — so a community this device mapped
/// itself is keyed by its *client uuid*, with the server id in a separate column. A
/// tracker row's `communityId` always comes from the inbox and is therefore always the
/// *server* id. Anything matching on one id alone silently misses every community the
/// handset created, which is the majority of them in the field.
void communityScopingGroup() {
  group('community scoping', () {
    late AppDatabase db;
    late TrackerRowRepository repo;

    setUp(() {
      db = AppDatabase.forTesting();
      repo = TrackerRowRepository(db, DeviceIdentityService(db),
          ProjectRepository(db), TrackerKindConfig.implementation);
    });

    tearDown(() => db.close());

    /// A community mapped on this device: local id is a client uuid, server id differs.
    Future<void> seedDeviceMapped() async {
      await db.into(db.communities).insert(CommunitiesCompanion.insert(
            id: 'client-uuid-1',
            serverId: const Value('srv-1'),
            projectId: 'proj-1',
            settlementName: 'Dawakin Kudu',
            payloadJson: '{}',
            syncState: SubmissionState.synced.name,
            capturedAt: DateTime(2026, 8, 1),
          ));
      await db.into(db.trackerRows).insert(TrackerRowsCompanion.insert(
            rowId: 'row-1',
            communityId: 'srv-1', // as the inbox delivers it
            rowVersion: 1,
            fieldsJson: jsonEncode(const {
              'row_id': 'row-1',
              'row_version': 1,
              'activity': 'Community dialogue',
              'status': 'planned',
            }),
            updatedAt: DateTime(2026, 8, 2),
          ));
    }

    test('a row is found by either of its community\'s two ids', () async {
      await seedDeviceMapped();

      expect(await repo.countIn('srv-1'), 1);
      expect(await repo.countIn('client-uuid-1'), 1,
          reason: 'the detail screen passes the route id, which is the local one');

      expect((await repo.rows(communityId: 'client-uuid-1')).map((r) => r.rowId), ['row-1']);
      expect((await repo.rows(communityId: 'srv-1')).map((r) => r.rowId), ['row-1']);
    });

    test('the community name resolves for a community this device mapped itself', () async {
      // The live bug: keyed on `row.id` alone, the card rendered with no community
      // name at all and sorted under the empty string.
      await seedDeviceMapped();

      final rows = await repo.rows();

      expect(rows, hasLength(1));
      expect(rows.single.communityName, 'Dawakin Kudu');
    });

    test('a different community is not counted', () async {
      await seedDeviceMapped();
      await db.into(db.communities).insert(CommunitiesCompanion.insert(
            id: 'srv-2',
            serverId: const Value('srv-2'),
            projectId: 'proj-1',
            settlementName: 'Kofar Mata',
            payloadJson: '{}',
            syncState: SubmissionState.synced.name,
            capturedAt: DateTime(2026, 8, 1),
          ));

      expect(await repo.countIn('srv-2'), 0);
      expect(await repo.rows(communityId: 'srv-2'), isEmpty);
    });
  });
}
