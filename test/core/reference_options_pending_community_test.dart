import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_commr/core/constants/submission_state.dart';
import 'package:smart_commr/core/data/geo_repository.dart';
import 'package:smart_commr/core/data/project_repository.dart';
import 'package:smart_commr/core/db/app_database.dart';
import 'package:smart_commr/features/capture/data/reference_repository.dart';

/// Mobile Phase 28: the community picker offers what this phone mapped, before
/// the web approves it (W-SYS-026) — so a worker can assess the community they
/// just mapped in the same visit.
void main() {
  late AppDatabase db;
  late ReferenceRepository refs;

  setUp(() {
    db = AppDatabase.forTesting();
    refs = ReferenceRepository(db, GeoRepository(db), ProjectRepository(db));
  });
  tearDown(() => db.close());

  Future<void> community(String id, String name,
      {String? serverId, String state = 'queued', String project = 'p1'}) =>
      db.into(db.communities).insert(CommunitiesCompanion.insert(
            id: id,
            serverId: Value(serverId),
            projectId: project,
            settlementName: name,
            payloadJson: '{}',
            syncState: state,
            capturedAt: DateTime.utc(2026, 10, 12),
          ));

  test('approved by server id, mapped here by client uuid and marked pending',
      () async {
    await community('local-1', 'Alpha');
    await community('local-2', 'Bravo', serverId: 'srv-2',
        state: SubmissionState.synced.name);
    await community('local-3', 'Charlie', state: SubmissionState.underReview.name);

    final options = await refs.optionsFor('community',
        projectId: 'p1', pendingSuffix: ' (pending review)');

    expect(options, [
      (value: 'local-1', name: 'Alpha (pending review)'),
      (value: 'srv-2', name: 'Bravo'),
      (value: 'local-3', name: 'Charlie (pending review)'),
    ]);
  });

  test('a community sent back for a fix is not offered', () async {
    await community('local-1', 'Alpha', state: SubmissionState.needsAttention.name);
    await community('local-2', 'Bravo', state: SubmissionState.superseded.name);

    expect(await refs.optionsFor('community', projectId: 'p1'), isEmpty);
  });

  test("another project's communities stay out", () async {
    await community('local-1', 'Alpha', project: 'p2');

    expect(await refs.optionsFor('community', projectId: 'p1'), isEmpty);
  });
}
