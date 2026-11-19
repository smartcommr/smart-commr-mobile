import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show OrderingTerm, Value;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:smart_commr/app/app.dart';
import 'package:smart_commr/app/di.dart';
import 'package:smart_commr/core/constants/submission_state.dart';
import 'package:smart_commr/core/db/app_database.dart';

import '../helpers/boot.dart';

/// MON-04 **v2** — the attendance sheet says which activity it is a sheet *for*
/// (W-MON-04-040).
///
/// v1 asked for a title and nothing else, so every downstream question about "the
/// attendance for this activity" was answered by inference: same community,
/// overlapping dates, similar words. Two things now depend on the answer being
/// exact, which is why the anchor exists:
///
///   * an **Activity Report** cites this sheet as its means of verification and
///     prints its attendees as a table;
///   * a **payment sheet** is validated against it — every payee must be on it.
///
/// v1 stays published and its own tests stay in `mon02_mon04_slice_test.dart`: a
/// record captured under a version still validates against that version (P-QA-5),
/// so exercising v1 is exercising a live path, not a legacy one.
Future<AppDatabase> _boot(WidgetTester tester) async {
  tester.view.physicalSize = const Size(1200, 6000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);

  await configureReadyDevice();
  final db = getIt<AppDatabase>();

  await db.into(db.formSchemas).insert(FormSchemasCompanion.insert(
        code: 'mon04_attendance',
        version: 2,
        schemaJson: File('test/golden/rendering/documents/mon04_attendance.v2.json')
            .readAsStringSync(),
        receivedAt: DateTime.now(),
      ));
  await db.into(db.refProjects).insert(
      RefProjectsCompanion.insert(id: 'project-1', name: 'Polio Outreach Kano'));
  await db.into(db.communities).insert(CommunitiesCompanion.insert(
        id: 'community-1',
        serverId: const Value('community-1'),
        projectId: 'project-1',
        settlementName: 'Dawakin Kudu',
        payloadJson: '{}',
        syncState: SubmissionState.synced.name,
        capturedAt: DateTime(2026, 9, 1),
      ));
  for (final (list, items) in [
    ('report_activity_source', [
      ('action_plan', 'Action Plan (MOB-08)'),
      ('transition_roadmap', 'Transition Road Map (MOB-18)'),
      ('unplanned', 'Unplanned activity'),
    ]),
    ('sex', [('male', 'Male'), ('female', 'Female')]),
    ('yes_no', [('yes', 'Yes'), ('no', 'No')]),
  ]) {
    var order = 0;
    for (final (code, label) in items) {
      await db.into(db.optionItems).insert(OptionItemsCompanion.insert(
            listCode: list,
            optionCode: code,
            labelEn: label,
            sortOrder: Value(order++),
          ));
    }
  }
  // One row in each tracker, as the inbox would have mirrored them.
  await db.into(db.trackerRows).insert(TrackerRowsCompanion.insert(
        rowId: 'row-1',
        communityId: 'community-1',
        rowVersion: 3,
        trackerId: const Value('itracker-1'),
        projectId: const Value('project-1'),
        fieldsJson: jsonEncode({
          'row_id': 'row-1',
          'row_version': 3,
          'activity': 'Household sensitisation drive',
          'status': 'ongoing',
          'start_date': '2026-09-10',
          'end_date': '2026-09-11',
        }),
        updatedAt: DateTime(2026, 9, 1),
      ));
  await db.into(db.trackerRows).insert(TrackerRowsCompanion.insert(
        rowId: 'trow-1',
        communityId: 'community-1',
        rowVersion: 2,
        trackerKind: const Value('transition'),
        trackerId: const Value('ttracker-1'),
        projectId: const Value('project-1'),
        fieldsJson: jsonEncode({
          'row_id': 'trow-1',
          'row_version': 2,
          'activity': 'Hand the register to the WDC',
          'status': 'planned',
          'activity_date': '2026-09-20',
        }),
        updatedAt: DateTime(2026, 9, 1),
      ));

  await tester.pumpWidget(const SmartCommrApp());
  await tester.pumpAndSettle();
  await landOnCapture(tester);
  return db;
}

Future<void> _openTool(WidgetTester tester, {String? community}) async {
  final query = community == null ? '' : '?community=$community';
  unawaited(getIt<GoRouter>().push('/tool/mon-04$query'));
  await tester.pumpAndSettle();
}

Future<void> _tap(WidgetTester tester, Finder target) async {
  await tester.ensureVisible(target.first);
  await tester.pumpAndSettle();
  await tester.tap(target.first);
  await tester.pumpAndSettle();
}

Future<void> _type(WidgetTester tester, Finder field, String text) async {
  await tester.ensureVisible(field.first);
  await tester.pumpAndSettle();
  await tester.enterText(field.first, text);
  await tester.pumpAndSettle();
}

Finder _textField(String label) => find.descendant(
      of: find.ancestor(of: find.text(label), matching: find.byType(MergeSemantics)).first,
      matching: find.byType(TextFormField),
    );

Future<Map<String, dynamic>> _draftPayload(AppDatabase db) async {
  final row = await (db.select(db.submissions)
        ..where((t) => t.toolCode.equals('mon04_attendance'))
        ..orderBy([(t) => OrderingTerm.desc(t.updatedAt)]))
      .getSingle();
  return jsonDecode(row.payloadJson) as Map<String, dynamic>;
}

void main() {
  setUp(() => getIt.reset());

  testWidgets('the plan-row id is never a box, and a tapped row fills the header',
      (tester) async {
    final db = await _boot(tester);
    await _openTool(tester, community: 'community-1');
    await _tap(tester, find.textContaining('Session'));

    expect(find.text('Plan row'), findsNothing);

    await _tap(tester, find.text('Action Plan (MOB-08)'));
    expect(find.text("From this community's plan"), findsOneWidget);
    expect(find.text('Household sensitisation drive'), findsOneWidget);
    // A roadmap row must not appear under the Action Plan.
    expect(find.text('Hand the register to the WDC'), findsNothing);

    await _tap(tester, find.text('Household sensitisation drive'));

    final payload = await _draftPayload(db);
    expect(payload['activity_source_kind'], 'action_plan');
    expect(payload['activity_source_id'], 'row-1');
    // MON-04's own header names — not REP-05's `start_date`/`end_date`.
    expect(payload['activity_title'], 'Household sensitisation drive');
    expect(payload['activity_start'], '2026-09-10');
    expect(payload['activity_end'], '2026-09-11');
  });

  testWidgets('the Transition Road Map lists the MON-03 rows, one date on both ends',
      (tester) async {
    final db = await _boot(tester);
    await _openTool(tester, community: 'community-1');
    await _tap(tester, find.textContaining('Session'));

    await _tap(tester, find.text('Transition Road Map (MOB-18)'));
    expect(find.text('Hand the register to the WDC'), findsOneWidget);
    expect(find.text('Household sensitisation drive'), findsNothing);

    await _tap(tester, find.text('Hand the register to the WDC'));

    final payload = await _draftPayload(db);
    expect(payload['activity_source_kind'], 'transition_roadmap');
    expect(payload['activity_source_id'], 'trow-1');
    expect(payload['activity_start'], '2026-09-20');
    expect(payload['activity_end'], '2026-09-20');
  });

  testWidgets('a tapped row fills blanks only — a corrected title survives',
      (tester) async {
    final db = await _boot(tester);
    await _openTool(tester, community: 'community-1');
    await _tap(tester, find.textContaining('Session'));
    await _type(tester, _textField('Activity title'), 'Drive with the WDC chair');

    await _tap(tester, find.text('Action Plan (MOB-08)'));
    await _tap(tester, find.text('Household sensitisation drive'));

    final payload = await _draftPayload(db);
    expect(payload['activity_source_id'], 'row-1');
    expect(payload['activity_title'], 'Drive with the WDC chair');
  });

  testWidgets('an unplanned activity offers no plan to pick from', (tester) async {
    final db = await _boot(tester);
    await _openTool(tester, community: 'community-1');
    await _tap(tester, find.textContaining('Session'));

    await _tap(tester, find.text('Unplanned activity'));

    expect(find.text("From this community's plan"), findsNothing);
    final payload = await _draftPayload(db);
    expect(payload['activity_source_kind'], 'unplanned');
  });

  testWidgets('the way into the paper path is still offered on v2', (tester) async {
    await _boot(tester);
    await _openTool(tester, community: 'community-1');
    await _tap(tester, find.textContaining('Session'));
    await _tap(tester, find.text('Action Plan (MOB-08)'));
    await _tap(tester, find.text('Household sensitisation drive'));

    // The anchor did not displace it: v2 adds two fields to the section and the
    // card is still there. What the photograph then carries is pinned in
    // `test/core/attendance_sheet_test.dart`, where the queue has a harness —
    // opening the camera screen here needs a device camera.
    expect(find.text('Signed on paper instead?'), findsOneWidget);

    // And it sits at the **foot** of the section, below the last header field
    // (asked for 2026-09-23). It used to render under `activity_title`, which put
    // it in the middle of a header the worker is still filling in. Asserted by
    // position rather than by the anchor property, because the position is the
    // thing that was wrong and the anchor is only how it is achieved.
    expect(
      tester.getTopLeft(find.text('Signed on paper instead?')).dy,
      greaterThan(tester.getTopLeft(find.text('End date')).dy),
    );
  });
}
