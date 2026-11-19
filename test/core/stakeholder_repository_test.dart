import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_commr/core/constants/submission_state.dart';
import 'package:smart_commr/core/db/app_database.dart';
import 'package:smart_commr/features/stakeholders/data/stakeholder_repository.dart';
import 'package:smart_commr/features/stakeholders/domain/quadrant.dart';

/// The stakeholder mirror (BUILD_PLAN 6.3): what the community list reads,
/// and the narrow window in which a worker may still correct a record.
void main() {
  late AppDatabase db;
  late StakeholderRepository repo;

  setUp(() {
    db = AppDatabase.forTesting();
    repo = StakeholderRepository(db);
  });
  tearDown(() => db.close());

  Future<void> capture(
    String id, {
    String community = 'community-1',
    String influence = 'high',
    String interest = 'high',
    String state = 'queued',
    int? batchNo,
    bool outbox = true,
  }) async {
    await db.into(db.submissions).insert(SubmissionsCompanion.insert(
          id: id,
          toolCode: 'mob05_stakeholder',
          formVersion: 1,
          payloadJson: '{"name":"Alhaji Musa","community":"$community"}',
          state: state,
          capturedAt: DateTime.utc(2026, 7, 28),
          seq: 1,
          updatedAt: DateTime.utc(2026, 7, 28),
        ));
    if (outbox) {
      await db.into(db.outboxEntries).insert(OutboxEntriesCompanion.insert(
            submissionId: id,
            batchNo: Value(batchNo),
            queuedAt: DateTime.utc(2026, 7, 28),
          ));
    }
    await repo.materializeFromSubmission(
      submissionId: id,
      projectId: 'project-1',
      payload: {
        'community': community,
        'name': 'Alhaji Musa',
        'role_in_community': 'Village head',
        'influence_level': influence,
        'interest_level': interest,
      },
      capturedAt: DateTime.utc(2026, 7, 28),
    );
  }

  test('the quadrant is derived on the way in, not on the way out', () async {
    await capture('s-1', influence: 'low', interest: 'high');
    final row = await repo.byId('s-1');
    expect(row!.quadrant, Quadrant.q3KeepInformed.code);
    expect(row.roleLabel, 'Village head');
  });

  test('a capture with no community is skipped, not guessed at', () async {
    // The submission is already queued and will reach the server; only the
    // local list has nowhere to put it.
    await repo.materializeFromSubmission(
      submissionId: 's-orphan',
      projectId: 'project-1',
      payload: {'name': 'Nobody'},
      capturedAt: DateTime.utc(2026, 7, 28),
    );
    expect(await repo.byId('s-orphan'), isNull);
  });

  test('re-materializing the same submission updates rather than duplicates',
      () async {
    await capture('s-1');
    // Re-submitting a withdrawn correction runs the materializer again over
    // the same client_uuid.
    await repo.materializeFromSubmission(
      submissionId: 's-1',
      projectId: 'project-1',
      payload: {
        'community': 'community-1',
        'name': 'Alhaji Musa',
        'influence_level': 'low',
        'interest_level': 'low',
      },
      capturedAt: DateTime.utc(2026, 7, 28),
    );
    final rows = await repo.inCommunity('community-1');
    expect(rows, hasLength(1));
    expect(rows.single.quadrant, Quadrant.q4Monitor);
  });

  test('the list reads the live submission state, never a stored copy',
      () async {
    await capture('s-1');
    expect((await repo.inCommunity('community-1')).single.state,
        SubmissionState.queued);

    // The sync engine moves the submission on; nothing tells the mirror.
    await (db.update(db.submissions)..where((t) => t.id.equals('s-1')))
        .write(SubmissionsCompanion(
      state: Value(SubmissionState.approved.name),
    ));

    final entry = (await repo.inCommunity('community-1')).single;
    expect(entry.state, SubmissionState.approved);
    expect(entry.isEditable, isFalse);
  });

  test('filters by quadrant while counting the whole community', () async {
    await capture('s-1', influence: 'high', interest: 'high');
    await capture('s-2', influence: 'low', interest: 'low');

    expect(await repo.countIn('community-1'), 2);
    expect(
      await repo.inCommunity('community-1', quadrant: Quadrant.q1KeyPlayers),
      hasLength(1),
    );
    expect(
      await repo.inCommunity('community-1', quadrant: Quadrant.q2KeepSatisfied),
      isEmpty,
    );
  });

  group('withdrawForEdit', () {
    test('reopens a queued record that has not left the phone', () async {
      await capture('s-1');
      expect((await repo.inCommunity('community-1')).single.isEditable, isTrue);

      expect(await repo.withdrawForEdit('s-1'), 's-1');

      // Back to a draft, out of the outbox, off the list — and the same
      // client_uuid, so what the server eventually receives is this record
      // corrected, not a second one beside it.
      final submission =
          await (db.select(db.submissions)..where((t) => t.id.equals('s-1')))
              .getSingle();
      expect(submission.state, SubmissionState.draft.name);
      expect(submission.payloadJson, contains('Alhaji Musa'));
      expect(await db.select(db.outboxEntries).get(), isEmpty);
      expect(await repo.inCommunity('community-1'), isEmpty);
    });

    test('refuses once the record carries a batch number', () async {
      // A batch number means a request may be in the air under an idempotency
      // key the server replays for seven days: an edit now would either
      // vanish or land, depending on whether the first attempt arrived.
      await capture('s-1', batchNo: 4);
      final entry = (await repo.inCommunity('community-1')).single;
      expect(entry.inFlight, isTrue);
      expect(entry.isEditable, isFalse);

      expect(await repo.withdrawForEdit('s-1'), isNull);
      expect(await db.select(db.outboxEntries).get(), hasLength(1));
      expect(
        (await (db.select(db.submissions)..where((t) => t.id.equals('s-1')))
                .getSingle())
            .state,
        SubmissionState.queued.name,
      );
    });

    test('refuses a record the server already has', () async {
      await capture('s-1', state: 'synced', outbox: false);
      expect((await repo.inCommunity('community-1')).single.isEditable, isFalse);
      expect(await repo.withdrawForEdit('s-1'), isNull);
      expect(await repo.inCommunity('community-1'), hasLength(1));
    });
  });
}
