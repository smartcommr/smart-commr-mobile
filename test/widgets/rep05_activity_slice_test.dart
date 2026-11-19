import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:smart_commr/app/app.dart';
import 'package:smart_commr/app/di.dart';
import 'package:smart_commr/core/constants/submission_state.dart';
import 'package:smart_commr/core/db/app_database.dart';

import '../helpers/boot.dart';

/// The REP-05 vertical slice — the activity report — against the production
/// document, through the real composition root.
///
/// The one genuinely new behaviour is the **plan-row picker**: an activity report
/// is about an Action Plan (MON-01) or Transition Road Map (MON-03) activity — or
/// none — and the rows of both are already on the device (`tracker_rows`). So the
/// document's `activity_source_id` is never a box; the card under "Where does this
/// activity come from?" lists the community's rows of the chosen kind, and one tap
/// fills the id and the header. No inbox slot and no migration were needed.
///
/// Also pinned: the community is **required** here (an activity belongs to one,
/// LGA/ward derive from it server-side), `unplanned` drops the row id at submit
/// (contract §6 skip logic), and the GESI total is device-computed.
Future<AppDatabase> _boot(WidgetTester tester) async {
  tester.view.physicalSize = const Size(1200, 4000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);

  await configureReadyDevice();
  final db = getIt<AppDatabase>();

  await db.into(db.formSchemas).insert(FormSchemasCompanion.insert(
        code: 'rep05_activity',
        version: 1,
        schemaJson: File('test/golden/rendering/documents/rep05_activity.v1.json')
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
        syncState: SubmissionState.queued.name,
        capturedAt: DateTime.now(),
      ));
  // The two option lists the header binds, as the reference pull would have
  // delivered them (the seed loader does not run under the test harness).
  for (final (list, items) in [
    ('report_activity_source', [('action_plan', 'Action Plan (MOB-08)'), ('transition_roadmap', 'Transition Road Map (MOB-18)'), ('unplanned', 'Unplanned activity')]),
    ('plan_activity_status', [('planned', 'Planned'), ('ongoing', 'Ongoing'), ('completed', 'Completed')]),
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
  // One row of each kind, as the inbox would have mirrored them.
  await db.into(db.trackerRows).insert(TrackerRowsCompanion.insert(
        rowId: 'row-1',
        communityId: 'community-1',
        rowVersion: 3,
        trackerId: const Value('itracker-1'),
        projectId: const Value('project-1'),
        fieldsJson: jsonEncode({
          'row_id': 'row-1',
          'row_version': 3,
          'activity': 'Community dialogue',
          'status': 'ongoing',
          'start_date': '2026-08-10',
          'end_date': '2026-08-12',
          'responsible': 'Amina Bello',
        }),
        updatedAt: DateTime(2026, 8, 1),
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
          'activity_date': '2026-09-01',
        }),
        updatedAt: DateTime(2026, 8, 1),
      ));

  await tester.pumpWidget(const SmartCommrApp());
  await tester.pumpAndSettle();
  await landOnCapture(tester);
  return db;
}

Future<void> _openTool(WidgetTester tester, {String? community}) async {
  final query = community == null ? '' : '?community=$community';
  unawaited(getIt<GoRouter>().push('/tool/rep-05$query'));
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

Future<void> _enter(WidgetTester tester, String section) async {
  await _tap(tester, find.text(section).last);
}

Future<void> _back(WidgetTester tester) async {
  await tester.pageBack();
  await tester.pumpAndSettle();
}

Future<void> _send(WidgetTester tester) async {
  await _tap(tester, find.text('Send'));
  await tester.pump(const Duration(seconds: 5));
  await tester.pumpAndSettle();
}

Future<List<Submission>> _queued(AppDatabase db) => (db.select(db.submissions)
      ..where((t) => t.state.equals(SubmissionState.queued.name)))
    .get();

Map<String, dynamic> _payloadOf(Submission row) =>
    jsonDecode(row.payloadJson) as Map<String, dynamic>;

void main() {
  setUp(() => getIt.reset());

  testWidgets('choosing the Action Plan lists that community\'s MON-01 rows only, '
      'and a tap fills the header', (tester) async {
    final db = await _boot(tester);
    await _openTool(tester, community: 'community-1');
    await _enter(tester, 'Activity information');

    // The plan-row id is never a box.
    expect(find.text('Plan row'), findsNothing);

    await _tap(tester, find.text('Action Plan (MOB-08)'));
    expect(find.text("From this community's plan"), findsOneWidget);
    expect(find.text('Community dialogue'), findsOneWidget);
    expect(find.text('Hand the register to the WDC'), findsNothing,
        reason: 'a roadmap row must not appear under the Action Plan');

    await _tap(tester, find.text('Community dialogue'));
    expect(find.text('Reporting on this activity'), findsOneWidget);
    // The title box now carries the row's activity.
    expect(find.text('Community dialogue'), findsWidgets);
    expect(find.text('Plan row'), findsNothing);
    await _back(tester);
    await _send(tester);

    final sent = await _queued(db);
    expect(sent, hasLength(1));
    expect(sent.single.toolCode, 'rep05_activity');
    expect(sent.single.communityId, 'community-1');
    final payload = _payloadOf(sent.single);
    expect(payload['activity_source_kind'], 'action_plan');
    expect(payload['activity_source_id'], 'row-1');
    expect(payload['activity_title'], 'Community dialogue');
    expect(payload['start_date'], '2026-08-10');
    expect(payload['end_date'], '2026-08-12');
    expect(payload['activity_status'], 'ongoing');
  });

  testWidgets('choosing the Transition Road Map lists the MON-03 rows instead',
      (tester) async {
    final db = await _boot(tester);
    await _openTool(tester, community: 'community-1');
    await _enter(tester, 'Activity information');

    await _tap(tester, find.text('Transition Road Map (MOB-18)'));
    expect(find.text('Hand the register to the WDC'), findsOneWidget);
    expect(find.text('Community dialogue'), findsNothing);

    await _tap(tester, find.text('Hand the register to the WDC'));
    await _back(tester);
    await _send(tester);

    final payload = _payloadOf((await _queued(db)).single);
    expect(payload['activity_source_kind'], 'transition_roadmap');
    expect(payload['activity_source_id'], 'trow-1');
    // A roadmap row has one date; it becomes both ends of the activity.
    expect(payload['start_date'], '2026-09-01');
    expect(payload['end_date'], '2026-09-01');
    expect(payload['activity_status'], 'planned');
  });

  testWidgets('a tapped row fills blanks only — a corrected title survives',
      (tester) async {
    final db = await _boot(tester);
    await _openTool(tester, community: 'community-1');
    await _enter(tester, 'Activity information');
    await _type(tester, _textField('Activity title'), 'Dialogue with the WDC chair');

    await _tap(tester, find.text('Action Plan (MOB-08)'));
    await _tap(tester, find.text('Community dialogue'));
    await _back(tester);
    await _send(tester);

    final payload = _payloadOf((await _queued(db)).single);
    expect(payload['activity_source_id'], 'row-1');
    expect(payload['activity_title'], 'Dialogue with the WDC chair');
  });

  testWidgets('switching to an unplanned activity drops the row id at submit',
      (tester) async {
    final db = await _boot(tester);
    await _openTool(tester, community: 'community-1');
    await _enter(tester, 'Activity information');

    await _tap(tester, find.text('Action Plan (MOB-08)'));
    await _tap(tester, find.text('Community dialogue'));
    await _tap(tester, find.text('Unplanned activity'));
    // The card belongs to a plan; an unplanned activity has none to pick from.
    expect(find.text("From this community's plan"), findsNothing);
    await _back(tester);
    await _send(tester);

    final payload = _payloadOf((await _queued(db)).single);
    expect(payload['activity_source_kind'], 'unplanned');
    expect(payload.containsKey('activity_source_id'), isFalse,
        reason: 'skip logic clears an answer its condition hid (contract §6)');
    // The title the row filled in is the worker's to keep.
    expect(payload['activity_title'], 'Community dialogue');
  });

  testWidgets('without a community the picker asks for one, and Send is refused',
      (tester) async {
    final db = await _boot(tester);
    await _openTool(tester);
    await _enter(tester, 'Activity information');

    await _tap(tester, find.text('Action Plan (MOB-08)'));
    expect(find.textContaining('Choose the community first'), findsOneWidget);
    expect(find.text('Community dialogue'), findsNothing);
    await _type(tester, _textField('Activity title'), 'Something that happened');
    await _back(tester);
    await _tap(tester, find.text('Send'));
    await tester.pumpAndSettle();

    // `community` is required: an activity belongs to one.
    expect(await _queued(db), isEmpty);
  });

  testWidgets('the GESI total is computed on device and lands in the payload',
      (tester) async {
    final db = await _boot(tester);
    await _openTool(tester, community: 'community-1');
    await _enter(tester, 'Activity information');
    await _tap(tester, find.text('Unplanned activity'));
    await _type(tester, _textField('Activity title'), 'Market sensitisation');
    await _back(tester);

    await _enter(tester, 'Gender equality and social inclusion');
    await _type(tester, _textField('Non-disability — male'), '2');
    await _type(tester, _textField('Non-disability — female'), '3');
    await _type(tester, _textField('Disability inclusion — male'), '1');
    await _type(tester, _textField('Disability inclusion — female'), '1');
    await tester.pumpAndSettle();
    expect(find.text('7'), findsOneWidget);
    await _back(tester);
    await _send(tester);

    final gesi = _payloadOf((await _queued(db)).single)['gesi'] as Map<String, dynamic>;
    expect(gesi['total'], 7);
    expect(gesi['non_disability_female'], 3);
  });
}
