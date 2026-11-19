import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_commr/core/constants/submission_state.dart';
import 'package:smart_commr/core/db/app_database.dart';
import 'package:smart_commr/core/services/device_identity_service.dart';
import 'package:smart_commr/features/capture/data/draft_repository.dart';

/// Deleting a refused record from the phone (the Needs-a-fix escape hatch).
///
/// A capture the server has refused for a reason no edit can fix is not a draft
/// and is not queued, so neither `discard` nor the sync engine will ever clear
/// it. Before this it sat in Needs a fix for good — and a worker retrying a
/// community three times left three of them there, each with a different error.
void main() {
  late AppDatabase db;
  late DraftRepository drafts;

  setUp(() {
    db = AppDatabase.forTesting();
    drafts = DraftRepository(db, DeviceIdentityService(db));
  });
  tearDown(() => db.close());

  Future<void> refused(String id, {String tool = 'mob04_community'}) async {
    final now = DateTime.utc(2026, 8, 18);
    await db.into(db.submissions).insert(SubmissionsCompanion.insert(
          id: id,
          toolCode: tool,
          formVersion: 1,
          payloadJson: '{}',
          state: SubmissionState.needsAttention.name,
          capturedAt: now,
          seq: 1,
          updatedAt: now,
          projectId: const Value('p1'),
        ));
  }

  test('a refused capture takes its local community with it', () async {
    // The whole point. `CommunityRepository.materialize` keys the mirror row on
    // the submission id, so a MOB-04 the server never accepted leaves a
    // community only this phone believes in — one that fills the picker and
    // gets named by later captures the server then refuses. Removing the
    // capture without it would clear the symptom and leave the cause.
    await refused('cap-1');
    await db.into(db.communities).insert(CommunitiesCompanion.insert(
          id: 'cap-1',
          projectId: 'p1',
          settlementName: 'sadauki',
          payloadJson: '{}',
          syncState: SubmissionState.needsAttention.name,
          capturedAt: DateTime.utc(2026, 8, 18),
        ));

    expect(await drafts.deleteLocalRecord('cap-1'), isTrue);

    expect(await db.select(db.submissions).get(), isEmpty);
    expect(await db.select(db.communities).get(), isEmpty);
  });

  test('a community the server has acknowledged is never deleted', () async {
    // Its record, not ours. `serverId` is the whole guard.
    await refused('cap-2');
    await db.into(db.communities).insert(CommunitiesCompanion.insert(
          id: 'cap-2',
          serverId: const Value('srv-9'),
          projectId: 'p1',
          settlementName: 'sadauki',
          payloadJson: '{}',
          syncState: SubmissionState.synced.name,
          capturedAt: DateTime.utc(2026, 8, 18),
        ));

    await drafts.deleteLocalRecord('cap-2');

    expect(await db.select(db.submissions).get(), isEmpty);
    expect(await db.select(db.communities).get(), hasLength(1));
  });

  test('the outbox row goes too, so nothing is left pointing at a ghost',
      () async {
    await refused('cap-3');
    await db.into(db.outboxEntries).insert(OutboxEntriesCompanion.insert(
        submissionId: 'cap-3', queuedAt: DateTime.utc(2026, 8, 18)));

    await drafts.deleteLocalRecord('cap-3');

    expect(await db.select(db.outboxEntries).get(), isEmpty);
  });

  test('deleting something already gone says so rather than claiming success',
      () async {
    expect(await drafts.deleteLocalRecord('never-existed'), isFalse);
  });

  test('one refused capture does not take its neighbours with it', () async {
    await refused('cap-4');
    await refused('cap-5');

    await drafts.deleteLocalRecord('cap-4');

    final left = await db.select(db.submissions).get();
    expect(left.map((r) => r.id), ['cap-5']);
  });
}
