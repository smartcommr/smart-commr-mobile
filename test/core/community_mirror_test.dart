import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_commr/core/constants/submission_state.dart';
import 'package:smart_commr/core/db/app_database.dart';
import 'package:smart_commr/features/communities/data/community_repository.dart';

/// The communities mirror, where a device's own capture and the server's copy
/// of it have to become one row (M-MOB04-020).
///
/// The two never met. A local row is keyed on the capture's **client_uuid**; the
/// server's `Community.id` is minted at **approval**, and no pull carries it
/// before then. `upsertFromServer` matched on that id alone, so the community a
/// worker mapped arrived back as a stranger and was inserted a second time —
/// the same settlement listed twice, once "Waiting to send" and once "Sent".
///
/// **Three ids, and telling them apart is the whole problem** — all UUIDs, so
/// nothing complains when the wrong one is used:
///
///  * `client_uuid` — minted on the device, keys the submission AND its mirror
///  * `Submission.id` — the server's, learned from the push id_map
///  * `Community.id` — the server's, minted at approval, seen only on a pull
///
/// `Community.source_submission_id` is the **second** of those, so linking it
/// back to the mirror takes a hop through the outbox. These fixtures use three
/// visibly different values on purpose: an earlier draft of this suite used the
/// client_uuid for `source_submission_id`, passed, and would have shipped a fix
/// that still duplicated on a real handset.
void main() {
  late AppDatabase db;
  late CommunityRepository repo;

  setUp(() {
    db = AppDatabase.forTesting();
    repo = CommunityRepository(db);
  });

  tearDown(() => db.close());

  /// Captures a community and pushes it, exactly as the device does: the mirror
  /// is keyed on the client_uuid, and the submission learns its server id from
  /// the id_map.
  Future<void> mapOne(String clientUuid, {String? submissionServerId}) async {
    await db.into(db.submissions).insert(SubmissionsCompanion.insert(
          id: clientUuid,
          toolCode: 'mob04_community',
          formVersion: 1,
          payloadJson: '{}',
          state: SubmissionState.synced.name,
          capturedAt: DateTime.utc(2026, 8, 11),
          seq: 1,
          serverId: Value(submissionServerId),
          updatedAt: DateTime.utc(2026, 8, 11),
        ));
    await repo.materializeFromSubmission(
      submissionId: clientUuid,
      projectId: 'project-1',
      payload: const {
        'settlement_name': 'Dawakin Kudu',
        'ward': 'ward-uuid',
        'estimated_population': 4200,
      },
      capturedAt: DateTime.utc(2026, 8, 11),
      syncState: SubmissionState.queued.name,
    );
  }

  Map<String, dynamic> fromServer({
    required String id,
    String? sourceSubmissionId,
    String name = 'Dawakin Kudu',
  }) =>
      {
        'id': id,
        'project': 'project-1',
        'ward': 'ward-uuid',
        'settlement_name': name,
        'estimated_population': 4200,
        'source_submission_id': sourceSubmissionId,
        'created_at': '2026-08-11T09:00:00Z',
      };

  test('the server\'s copy of my own capture updates it, never duplicates it',
      () async {
    // The three ids, as a real chain produced them on 2026-08-11.
    const clientUuid = '019ff244-e25f-78ff-9b82-869948b4f12d';
    const submissionServerId = '019ff24d-9f05-7b11-85b0-fcb1a97192e6';
    const communityServerId = '019ff2fd-d9ae-74a0-96e8-3c41aae107aa';
    await mapOne(clientUuid, submissionServerId: submissionServerId);

    // Approval mints a Community id the device has never seen, and names the
    // capture by the SERVER's submission id — not the client_uuid.
    await repo.upsertFromServer(fromServer(
      id: communityServerId,
      sourceSubmissionId: submissionServerId,
    ));

    final rows = await repo.inProject('project-1');
    expect(rows, hasLength(1), reason: 'one community, not two');
    expect(rows.single.id, clientUuid, reason: 'still keyed on the capture');
    expect(rows.single.serverId, communityServerId);
    expect(rows.single.syncState, SubmissionState.synced.name);
  });

  test('a capture whose push has not landed yet is left alone', () async {
    // No serverId on the submission means the id_map has not been applied, so
    // there is nothing to resolve against. The server cannot be sending this
    // community back yet either — it is materialized from a record it has.
    // The row must simply survive, unmatched and unduplicated.
    await mapOne('client-uuid');

    await repo.upsertFromServer(
        fromServer(id: 'other-community', sourceSubmissionId: 'unknown-id',
            name: 'Rano'));

    final rows = await repo.inProject('project-1');
    expect(rows, hasLength(2));
    expect(rows.map((r) => r.id), containsAll(['client-uuid', 'other-community']));
  });

  test('a community mapped on the web still arrives', () async {
    // No source submission: nothing on this device to match, so it is new.
    await repo.upsertFromServer(fromServer(id: 'web-community', name: 'Rano'));

    final rows = await repo.inProject('project-1');
    expect(rows, hasLength(1));
    expect(rows.single.id, 'web-community');
    expect(rows.single.settlementName, 'Rano');
  });

  test('a null source_submission_id never collides with another row', () async {
    // The match must not treat "no link" as "matches anything". Two web-made
    // communities are two communities.
    await repo.upsertFromServer(fromServer(id: 'web-1', name: 'Rano'));
    await repo.upsertFromServer(fromServer(id: 'web-2', name: 'Bunkure'));

    expect(await repo.inProject('project-1'), hasLength(2));
  });

  test('a row wrongly stamped by an older build is repaired, not duplicated',
      () async {
    // Builds before 2026-08-11 wrote the *Submission* server id into
    // communities.serverId from the push id_map. Such a row matches neither id
    // the server sends, so it duplicated. It is now matched on the capture and
    // corrected in place, which is what stops the duplicate re-appearing on
    // every handset already carrying one.
    const clientUuid = 'client-uuid';
    await mapOne(clientUuid, submissionServerId: 'submission-server-id');
    await db.customStatement(
      "UPDATE communities SET server_id = 'submission-server-id' WHERE id = ?",
      [clientUuid],
    );

    await repo.upsertFromServer(fromServer(
      id: 'server-community-id',
      sourceSubmissionId: 'submission-server-id',
    ));

    final rows = await repo.inProject('project-1');
    expect(rows, hasLength(1));
    expect(rows.single.serverId, 'server-community-id',
        reason: 'the Community id, not the Submission id');
  });

  test('re-pulling the same community is idempotent', () async {
    const clientUuid = 'client-uuid';
    await mapOne(clientUuid, submissionServerId: 'submission-server-id');
    final row = fromServer(
      id: 'server-community-id',
      sourceSubmissionId: 'submission-server-id',
    );

    await repo.upsertFromServer(row);
    await repo.upsertFromServer(row);
    await repo.upsertFromServer(row);

    expect(await repo.inProject('project-1'), hasLength(1));
  });
}
