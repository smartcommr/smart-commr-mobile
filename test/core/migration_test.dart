import 'dart:convert';

// ignore_for_file: prefer_single_quotes — SQL literals are single-quoted,
// so the Dart strings around them use double quotes.
import 'package:drift/drift.dart' show Value;
import 'package:drift_dev/api/migrations_native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_commr/core/db/app_database.dart';
import 'package:smart_commr/core/db/tables.dart';

import '../generated_migrations/schema.dart';
import '../generated_migrations/schema_v1.dart' as v1;
import '../generated_migrations/schema_v2.dart' as v2;
import '../generated_migrations/schema_v3.dart' as v3;
import '../generated_migrations/schema_v4.dart' as v4;
import '../generated_migrations/schema_v5.dart' as v5;
import '../generated_migrations/schema_v6.dart' as v6;
import '../generated_migrations/schema_v7.dart' as v7;
import '../generated_migrations/schema_v8.dart' as v8;
import '../generated_migrations/schema_v9.dart' as v9;

/// Schema migrations (invariants checklist: every drift schema change ships
/// with an exported snapshot and a migration test).
///
/// The snapshots in `drift_schemas/` are dumped with
/// `dart run drift_dev schema dump lib/core/db/app_database.dart drift_schemas/`
/// and the helpers here with
/// `dart run drift_dev schema generate drift_schemas/ test/generated_migrations/`.
///
/// This matters more than usual for this app: the database holds captures a
/// field worker cannot re-collect, so an upgrade that drops a table is data
/// loss in a place with no backup (M-NFR-001).
void main() {
  late SchemaVerifier verifier;

  setUpAll(() => verifier = SchemaVerifier(GeneratedHelper()));

  test('v1 → current keeps the data already on the device', () async {
    // A device mid-phase holds reference rows and, more importantly, drafts.
    final schema = await verifier.schemaAt(1);
    final old = v1.DatabaseAtV1(schema.newConnection());
    await old.customStatement(
      "INSERT INTO ref_states (code, name) VALUES ('NG-KN', 'Kano')",
    );
    await old.customStatement(
      "INSERT INTO submissions (id, tool_code, form_version, payload_json, "
      "state, captured_at, seq, updated_at) VALUES "
      "('draft-1', 'mob04_community', 1, "
      "'{\"settlement_name\":\"Dawakin Kudu\"}', "
      "'draft', 1750000000, 0, 1750000000)",
    );
    await old.close();

    final db = AppDatabase.forTesting(schema.newConnection());
    addTearDown(db.close);
    await verifier.migrateAndValidate(db, 10);

    // The v2 column exists and is null until the next reference sync
    // replaces the geo snapshot wholesale.
    final states = await db.select(db.refStates).get();
    expect(states.single.code, 'NG-KN');
    expect(states.single.id, isNull);

    // The draft — the thing that cannot be re-collected — survived.
    final drafts = await db.select(db.submissions).get();
    expect(drafts.single.id, 'draft-1');
    expect(drafts.single.payloadJson, contains('Dawakin Kudu'));
  });

  test('v2 → current arrives at the declared schema', () async {
    final db = AppDatabase.forTesting(await verifier.startAt(2));
    addTearDown(db.close);

    await verifier.migrateAndValidate(db, 10);
  });

  test('v1 → current in one step, as a device that skipped a release upgrades',
      () async {
    final db = AppDatabase.forTesting(await verifier.startAt(1));
    addTearDown(db.close);

    await verifier.migrateAndValidate(db, 10);
  });

  test('v2 → current keeps a queued capture and its place in the outbox', () async {
    // The worst case for this upgrade: a handset that has been offline for
    // days, holding captures the worker cannot redo, upgrading before it
    // ever reaches a network. Nothing may be lost and nothing may lose its
    // position in line (push order is seq order).
    final schema = await verifier.schemaAt(2);
    final old = v2.DatabaseAtV2(schema.newConnection());
    await old.customStatement(
      "INSERT INTO submissions (id, tool_code, form_version, payload_json, "
      "state, captured_at, seq, updated_at) VALUES "
      "('queued-1', 'mob04_community', 1, "
      "'{\"settlement_name\":\"Dawakin Kudu\"}', "
      "'queued', 1750000000, 7, 1750000000)",
    );
    await old.customStatement(
      "INSERT INTO outbox_entries (submission_id, attempt_count, queued_at) "
      "VALUES ('queued-1', 2, 1750000000)",
    );
    await old.close();

    final db = AppDatabase.forTesting(schema.newConnection());
    addTearDown(db.close);
    await verifier.migrateAndValidate(db, 10);

    final queued = await db.select(db.submissions).getSingle();
    expect(queued.id, 'queued-1');
    expect(queued.seq, 7);
    expect(queued.payloadJson, contains('Dawakin Kudu'));
    expect(queued.attentionCode, isNull);

    // Still in the outbox, still eligible immediately: a nextAttemptAt of
    // null means "send now", so the upgrade does not silently park a queue.
    final outbox = await db.select(db.outboxEntries).getSingle();
    expect(outbox.submissionId, 'queued-1');
    expect(outbox.attemptCount, 2);
    expect(outbox.nextAttemptAt, isNull);
  });

  test('v3 → v4 adds the stakeholder mirror without touching a visit',
      () async {
    // A handset partway through a community visit: the community it just
    // mapped is in the mirror, its capture is queued, and the app updates.
    // Phase 6 adds a table; it may not cost the worker the visit.
    final schema = await verifier.schemaAt(3);
    final old = v3.DatabaseAtV3(schema.newConnection());
    await old.customStatement(
      "INSERT INTO communities (id, project_id, settlement_name, "
      "payload_json, sync_state, captured_at, flagged_duplicate) VALUES "
      "('comm-1', 'proj-1', 'Dawakin Kudu', '{}', 'queued', 1750000000, 0)",
    );
    await old.customStatement(
      "INSERT INTO submissions (id, tool_code, form_version, payload_json, "
      "state, captured_at, seq, updated_at) VALUES "
      "('comm-1', 'mob04_community', 1, '{}', 'queued', 1750000000, 3, "
      "1750000000)",
    );
    await old.close();

    final db = AppDatabase.forTesting(schema.newConnection());
    addTearDown(db.close);
    await verifier.migrateAndValidate(db, 10);

    expect((await db.select(db.communities).getSingle()).settlementName,
        'Dawakin Kudu');
    expect((await db.select(db.submissions).getSingle()).seq, 3);

    // The new table exists and is empty — nothing is backfilled from
    // payloads, by design (see the v4 note in AppDatabase.migration).
    expect(await db.select(db.stakeholders).get(), isEmpty);
  });

  test('v4 → v5 opens the three unused tables without disturbing a capture',
      () async {
    // Phase 9 gives TrackerRows, DipDays and MediaIndexEntries their first
    // reader. All three have existed since v1 and no code has ever inserted a
    // row, so there is nothing to backfill — but the handset doing the upgrade
    // may well be holding a queued capture, and that is what must not move.
    final schema = await verifier.schemaAt(4);
    final old = v4.DatabaseAtV4(schema.newConnection());
    await old.customStatement(
      "INSERT INTO submissions (id, tool_code, form_version, payload_json, "
      "state, captured_at, seq, updated_at) VALUES "
      "('queued-9', 'mob09_needs', 1, '{\"water_sources\":[\"borehole\"]}', "
      "'queued', 1750000000, 7, 1750000000)",
    );
    await old.customStatement(
      "INSERT INTO outbox_entries (submission_id, batch_no, attempt_count, "
      "queued_at) VALUES ('queued-9', 3, 1, 1750000000)",
    );
    await old.close();

    final db = AppDatabase.forTesting(schema.newConnection());
    addTearDown(db.close);
    await verifier.migrateAndValidate(db, 10);

    // The capture and its place in line are untouched — including the batch
    // number, which is what lets an in-flight batch replay under the same
    // idempotency key instead of being sent twice.
    final queued = await db.select(db.submissions).getSingle();
    expect(queued.payloadJson, contains('borehole'));
    expect(queued.seq, 7);
    final outbox = await db.select(db.outboxEntries).getSingle();
    expect(outbox.batchNo, 3);
    expect(outbox.attemptCount, 1);

    // The three tables are reachable and empty, and the new columns are there
    // to be written — a row round-trips through each.
    expect(await db.select(db.trackerRows).get(), isEmpty);
    expect(await db.select(db.dipDays).get(), isEmpty);
    expect(await db.select(db.mediaIndexEntries).get(), isEmpty);

    await db.into(db.trackerRows).insert(TrackerRowsCompanion.insert(
          rowId: 'row-1',
          communityId: 'comm-1',
          rowVersion: 2,
          fieldsJson: '{"activity":"Vaccinate"}',
          updatedAt: DateTime.fromMillisecondsSinceEpoch(1750000000000),
          trackerId: const Value('tracker-1'),
        ));
    expect((await db.select(db.trackerRows).getSingle()).trackerId, 'tracker-1');

    await db.into(db.dipDays).insert(DipDaysCompanion.insert(
          id: 'day-1',
          teamId: 'TEAM-04',
          dayDate: DateTime.fromMillisecondsSinceEpoch(1750000000000),
          settlement: 'Kofar Gabas',
          distanceFromMeetingPoint: const Value('3 km'),
          estimatedTravelTime: const Value('45 minutes'),
        ));
    final day = await db.select(db.dipDays).getSingle();
    // The two §7.5 fields stay two fields — joining them would invent a format.
    expect(day.distanceFromMeetingPoint, '3 km');
    expect(day.estimatedTravelTime, '45 minutes');

    await db.into(db.mediaIndexEntries).insert(MediaIndexEntriesCompanion.insert(
          sha256: 'abc123',
          path: '/data/media/abc123.jpg',
          kind: 'photo',
          uploadState: 'pending',
          bytes: 2048,
          createdAt: DateTime.fromMillisecondsSinceEpoch(1750000000000),
        ));
    final media = await db.select(db.mediaIndexEntries).getSingle();
    expect(media.attemptCount, 0);
    expect(media.serverMediaId, isNull);
  });

  test('v5 → current adds the org profile mirror and leaves a queued capture alone',
      () async {
    // Phase 11.5 adds one table and nothing else. It holds a read cache, so there
    // is nothing to backfill — but a handset upgrading mid-visit is very likely
    // holding a capture and a photographed sheet, and neither may move.
    final schema = await verifier.schemaAt(5);
    final old = v5.DatabaseAtV5(schema.newConnection());
    await old.customStatement(
      "INSERT INTO submissions (id, tool_code, form_version, payload_json, "
      "state, captured_at, seq, updated_at) VALUES "
      "('queued-11', 'mon04_attendance', 1, '{\"activity_title\":\"Ward dialogue\"}', "
      "'queued', 1750000000, 12, 1750000000)",
    );
    await old.customStatement(
      "INSERT INTO media_index_entries (sha256, path, kind, upload_state, bytes, "
      "created_at, attempt_count, server_media_id) VALUES "
      "('sheet-digest', '/data/media/sheet-digest.bin', 'photo', 'uploaded', "
      "204800, 1750000000, 1, 'media-7')",
    );
    await old.close();

    final db = AppDatabase.forTesting(schema.newConnection());
    addTearDown(db.close);
    await verifier.migrateAndValidate(db, 10);

    // The capture keeps its place in line.
    final queued = await db.select(db.submissions).getSingle();
    expect(queued.seq, 12);
    expect(queued.payloadJson, contains('Ward dialogue'));

    // And the half-uploaded sheet keeps the ids that ARE its state machine —
    // losing `serverMediaId` here would make the next drain ask for a second
    // upload url and park the same sheet twice.
    final sheet = await db.select(db.mediaIndexEntries).getSingle();
    expect(sheet.serverMediaId, 'media-7');
    expect(sheet.uploadState, 'uploaded');
    expect(sheet.attemptCount, 1);

    // The new table is reachable, empty, and round-trips a row.
    expect(await db.select(db.orgProfile).get(), isEmpty);
    await db.into(db.orgProfile).insert(OrgProfileCompanion.insert(
          id: kOrgProfileSingleton,
          orgName: 'eHealth Africa',
          profileJson: '{"org_name":"eHealth Africa"}',
          complianceJson: '{"supplied":3,"total":18,"percent":17}',
          fetchedAt: DateTime.fromMillisecondsSinceEpoch(1750000000000),
        ));
    final org = await db.select(db.orgProfile).getSingle();
    expect(org.orgName, 'eHealth Africa');
    expect(org.logoPath, isNull);
  });

  test('v6 → v7 keeps every project visible and every queued capture in place',
      () async {
    // Project scoping. The assertion that matters is the *default*: a device
    // upgrading has never been told which projects its user holds, so every
    // project it already mirrors must stay visible until a reference pull says
    // otherwise. Defaulting the other way blanks the handset at upgrade and
    // leaves it blank until it finds signal — a whole round lost to a column.
    final schema = await verifier.schemaAt(6);
    final old = v6.DatabaseAtV6(schema.newConnection());
    await old.customStatement(
      "INSERT INTO ref_projects (id, name, active) VALUES "
      "('proj-a', 'Kano Round 3', 1), ('proj-b', 'Jigawa Round 1', 1)",
    );
    await old.customStatement(
      "INSERT INTO tracker_rows (row_id, community_id, row_version, "
      "fields_json, updated_at) VALUES "
      "('row-1', 'comm-1', 4, '{\"activity\":\"Dialogue\"}', 1750000000)",
    );
    await old.customStatement(
      "INSERT INTO submissions (id, tool_code, form_version, payload_json, "
      "state, captured_at, seq, updated_at) VALUES "
      "('queued-12', 'mob04_community', 1, '{\"settlement_name\":\"Dawakin\"}', "
      "'queued', 1750000000, 31, 1750000000)",
    );
    await old.customStatement(
      "INSERT INTO outbox_entries (submission_id, queued_at, attempt_count) "
      "VALUES ('queued-12', 1750000000, 2)",
    );
    await old.close();

    final db = AppDatabase.forTesting(schema.newConnection());
    addTearDown(db.close);
    await verifier.migrateAndValidate(db, 10);

    // Both projects survive and both are assigned — fail-open, by default.
    final projects = await db.select(db.refProjects).get();
    expect(projects, hasLength(2));
    expect(projects.every((p) => p.assigned), isTrue,
        reason: 'an upgraded device has been told nothing, so it hides nothing');

    // The tracker row survives with an unresolved project, which reads as
    // visible rather than as unassigned.
    final row = await db.select(db.trackerRows).getSingle();
    expect(row.rowId, 'row-1');
    expect(row.rowVersion, 4);
    expect(row.projectId, isNull);

    // And the queued capture keeps its place in the queue, attempts and all.
    final queued = await db.select(db.submissions).getSingle();
    expect(queued.seq, 31);
    final outbox = await db.select(db.outboxEntries).getSingle();
    expect(outbox.submissionId, 'queued-12');
    expect(outbox.attemptCount, 2);
  });

  test('v7 → v8 keeps every mirrored row and files it as MON-01\'s', () async {
    // A second living tracker joins the mirror, so a row has to say which one it
    // belongs to. The assertion that matters is the *default*: every row already in
    // the table is MON-01's, so `implementation` states a fact about them rather than
    // leaving one to be inferred — and a row that came out of this migration
    // unlabelled would surface in the wrong tool's list, which is the one outcome
    // worth engineering against.
    final schema = await verifier.schemaAt(7);
    final old = v7.DatabaseAtV7(schema.newConnection());
    await old.customStatement(
      "INSERT INTO tracker_rows (row_id, community_id, row_version, "
      "fields_json, pending_delta_json, updated_at, tracker_id, project_id) VALUES "
      "('row-1', 'comm-1', 4, '{\"activity\":\"Dialogue\"}', "
      "'{\"status\":\"ongoing\"}', 1750000000, 'tracker-1', 'proj-a')",
    );
    await old.close();

    final db = AppDatabase.forTesting(schema.newConnection());
    addTearDown(db.close);
    await verifier.migrateAndValidate(db, 10);

    final row = await db.select(db.trackerRows).getSingle();
    expect(row.trackerKind, 'implementation');
    // …and the unsent edit is still there, which is the thing a worker would lose.
    expect(row.pendingDeltaJson, jsonEncode({'status': 'ongoing'}));
    expect(row.rowVersion, 4);
    expect(row.trackerId, 'tracker-1');
    expect(row.projectId, 'proj-a');
  });

  test('v8 → v9 opens the plan-header mirror and leaves the schedule alone',
      () async {
    // The DIP headers get a table of their own rather than a status column on
    // `dip_days`, because that table *is* the approved schedule and every
    // reader of it assumes so (rep_context_gate_test pins the argument). The
    // assertion here is the boring one that matters: a cached day survives.
    final schema = await verifier.schemaAt(8);
    final old = v8.DatabaseAtV8(schema.newConnection());
    await old.customStatement(
      "INSERT INTO dip_days (id, team_id, day_date, settlement, revision, plan_id) "
      "VALUES ('day-1', 'T-04', 1790000000, 'Kofar Gabas', 0, 'plan-1')",
    );
    await old.close();

    final db = AppDatabase.forTesting(schema.newConnection());
    addTearDown(db.close);
    await verifier.migrateAndValidate(db, 10);

    final day = await db.select(db.dipDays).getSingle();
    expect(day.settlement, 'Kofar Gabas');
    expect(day.planId, 'plan-1');
    // …and the new mirror is there, empty, ready for the next inbox pull.
    expect(await db.select(db.dipPlans).get(), isEmpty);
  });

  test('v9 → v10 adds the pending-outcome columns and keeps a cached day',
      () async {
    // The recorded outcome rides `payload_json`; only the unsent edit needed
    // columns (mobile phase 24). A day already on the device survives with
    // nothing pending, which is the honest state for a row that predates it.
    final schema = await verifier.schemaAt(9);
    final old = v9.DatabaseAtV9(schema.newConnection());
    await old.customStatement(
      "INSERT INTO dip_days (id, team_id, day_date, settlement, revision, plan_id, payload_json) "
      "VALUES ('day-1', 'T-04', 1790000000, 'Kofar Gabas', 0, 'plan-1', "
      "'{\"outcome\":{\"status\":\"\",\"outcome_version\":1}}')",
    );
    await old.close();

    final db = AppDatabase.forTesting(schema.newConnection());
    addTearDown(db.close);
    await verifier.migrateAndValidate(db, 10);

    final day = await db.select(db.dipDays).getSingle();
    expect(day.settlement, 'Kofar Gabas');
    expect(day.pendingOutcomeJson, isNull);
    expect(day.pendingSubmissionId, isNull);
    expect(day.payloadJson, contains('outcome_version'));
  });

  test('a fresh install creates the current schema directly', () async {
    final db = AppDatabase.forTesting();
    addTearDown(db.close);

    await db.into(db.refStates).insert(RefStatesCompanion.insert(
          id: const Value('11111111-1111-4111-8111-111111111111'),
          code: 'NG-KN',
          name: 'Kano',
        ));
    final row = await db.select(db.refStates).getSingle();
    expect(row.id, '11111111-1111-4111-8111-111111111111');

    // The diagnostics ring buffer exists on a clean install too (5.9).
    await db.into(db.diagEntries).insert(DiagEntriesCompanion.insert(
          at: DateTime.utc(2026, 7, 26),
          level: 'info',
          event: 'boot',
        ));
    expect(await db.select(db.diagEntries).get(), hasLength(1));
  });
}
