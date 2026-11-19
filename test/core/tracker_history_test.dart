import 'package:flutter_test/flutter_test.dart';
import 'package:smart_commr/features/tracker/data/tracker_history_repository.dart';
import 'package:smart_commr/features/tracker/domain/tracker_kind.dart';

import '../helpers/fake_http.dart';

/// The row-history read (FR-W-060 step 3, the handset's half).
///
/// The one read path in this app that goes to the network rather than to drift, so the
/// two things worth pinning are the shape it parses and what it does when the server is
/// not there — history is provenance, never a decision input, so an unreachable server
/// must degrade to "nothing to show yet" and never to a broken screen.
void main() {
  const path =
      'GET /api/v1/communities/comm-1/trackers/implementation/history';

  late FakeHttp http;
  late TrackerHistoryRepository repo;

  setUp(() {
    http = FakeHttp();
    repo = TrackerHistoryRepository(fakeApiClient(http));
  });

  test('parses the server trail newest-first, keeping the raw diff values', () async {
    http.ok(path, [
      {
        'row_id': 'row-1',
        'row_version': 3,
        'diff': {
          'status': {'from': 'planned', 'to': 'ongoing'},
          'comments': {'from': '', 'to': 'Vials arrived'},
        },
        'source': 'sync',
        'actor': 'Amina Bello',
        'at': '2026-08-27T10:00:00Z',
      },
      {
        'row_id': 'row-1',
        'row_version': 1,
        'diff': {
          'activity': {'from': null, 'to': 'Community dialogue'}
        },
        'source': 'plan_seed',
        'actor': null,
        'at': '2026-08-01T09:00:00Z',
      },
    ]);

    final changes = await repo.forRow(
        communityId: 'comm-1',
        rowId: 'row-1',
        config: TrackerKindConfig.implementation,
      );

    expect(changes, hasLength(2));
    expect(changes.first.rowVersion, 3);
    expect(changes.first.actor, 'Amina Bello');
    expect(changes.first.source, 'sync');
    // Codes stay codes here; resolving them is the view's job, because only the view
    // knows which locale to resolve into.
    expect(changes.first.diff['status'], {'from': 'planned', 'to': 'ongoing'});
    // A plan put the row there, so there is no actor to name.
    expect(changes.last.actor, isNull);
    expect(changes.last.source, 'plan_seed');
  });

  test('sends the row id as a query parameter, so the read stays small', () async {
    http.ok(path, const []);

    await repo.forRow(
        communityId: 'comm-1',
        rowId: 'row-1',
        config: TrackerKindConfig.implementation,
      );

    expect(http.seen.single.queryParameters['row_id'], 'row-1');
  });

  test('an unreachable server throws rather than inventing an empty history', () async {
    // The distinction the sheet needs: "no changes yet" and "could not ask" are
    // different sentences, and showing the first when the second is true is a lie.
    http.offline(path);

    expect(
      () => repo.forRow(
        communityId: 'comm-1',
        rowId: 'row-1',
        config: TrackerKindConfig.implementation,
      ),
      throwsA(anything),
    );
  });

  test('a malformed entry is skipped rather than taking the whole trail down', () async {
    http.ok(path, [
      'not an object',
      {
        'row_version': 2,
        'diff': {
          'status': {'from': 'planned', 'to': 'blocked'}
        },
        'source': 'web',
        'actor': 'Musa Sani',
        'at': 'not a date',
      },
    ]);

    final changes = await repo.forRow(
        communityId: 'comm-1',
        rowId: 'row-1',
        config: TrackerKindConfig.implementation,
      );

    expect(changes, hasLength(1));
    expect(changes.single.rowVersion, 2);
    expect(changes.single.at, isNull, reason: 'an unparseable date is absent, not a crash');
  });

  test('the transition config reads the transition trail, not MON-01\'s', () async {
    // The bug this pins is silent: MON-01's path answers for a MON-03 row id with an
    // empty trail and a 200, so the sheet would say "no changes yet" about a row with
    // a history — provenance that reads as absence.
    const transitionPath =
        'GET /api/v1/communities/comm-1/trackers/transition/history';
    http.ok(transitionPath, const []);

    await repo.forRow(
      communityId: 'comm-1',
      rowId: 'row-1',
      config: TrackerKindConfig.transition,
    );

    expect(http.seen.single.path,
        '/api/v1/communities/comm-1/trackers/transition/history');
  });
}
