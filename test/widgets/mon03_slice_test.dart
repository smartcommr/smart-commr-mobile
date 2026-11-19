import 'dart:async';
import 'dart:convert';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:smart_commr/app/app.dart';
import 'package:smart_commr/app/di.dart';
import 'package:smart_commr/core/constants/submission_state.dart';
import 'package:smart_commr/core/db/app_database.dart';
import 'package:smart_commr/features/tracker/domain/tracker_kind.dart';

import '../helpers/boot.dart';

/// MON-03 through the real router and the real screen (M-MON03-010..030).
///
/// The Transition Tracker shares every line of code with the Implementation Plan and
/// differs only by its [TrackerKindConfig]. So this file deliberately does **not**
/// re-test the delta machinery, the stale path, the reconcile or the community
/// selector — `mon01_slice_test.dart` covers those once, and duplicating them here
/// would mean two places to fix every future change to the same code.
///
/// What is tested here is exactly what the config decides: the title, the columns the
/// sheet offers, the tool code the delta rides, and — the one that matters most — that
/// this tool cannot see MON-01's rows even though they sit in the same table.
Future<AppDatabase> _boot(WidgetTester tester) async {
  tester.view.physicalSize = const Size(1200, 2600);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);

  await configureReadyDevice();
  final db = getIt<AppDatabase>();
  // A returning worker, so the list is showing rather than prompting. The key is the
  // transition one: choosing a community in one tool must not choose it in the other.
  await db.kvPut(TrackerKindConfig.transition.rememberedCommunityKey, 'comm-1');
  await _seedStatuses(db);
  await db.into(db.refProjects).insert(
      RefProjectsCompanion.insert(id: 'project-1', name: 'Dashboard Demo'));
  await db.into(db.communities).insert(CommunitiesCompanion.insert(
        id: 'comm-1',
        serverId: const Value('comm-1'),
        projectId: 'project-1',
        settlementName: 'Dawakin Kudu',
        payloadJson: '{}',
        syncState: SubmissionState.synced.name,
        capturedAt: DateTime(2026, 8, 1),
      ));
  return db;
}

/// `plan_activity_status` — the same list MON-01 binds, which is the point: a status an
/// admin adds appears in both trackers or in neither.
Future<void> _seedStatuses(AppDatabase db) async {
  var order = 0;
  for (final (code, label) in const [
    ('planned', 'Planned'),
    ('ongoing', 'Ongoing'),
    ('completed', 'Completed'),
  ]) {
    await db.into(db.optionItems).insert(OptionItemsCompanion.insert(
          listCode: 'plan_activity_status',
          optionCode: code,
          labelEn: label,
          sortOrder: Value(order++),
        ));
  }
}

Future<void> _seedTransitionRow(AppDatabase db) =>
    db.into(db.trackerRows).insert(TrackerRowsCompanion.insert(
          rowId: 'trow-1',
          communityId: 'comm-1',
          rowVersion: 2,
          trackerKind: const Value('transition'),
          trackerId: const Value('ttracker-1'),
          fieldsJson: jsonEncode({
            'row_id': 'trow-1',
            'row_version': 2,
            'activity': 'Hand the register to the WDC',
            'status': 'planned',
            'responsible': 'Ward development committee',
            'timeline': '2026-09',
            'activity_date': '',
            'follow_up_action': '',
          }),
          updatedAt: DateTime(2026, 8, 1),
        ));

/// A MON-01 row on the same community, which is the real arrangement — a community
/// with both an Action Plan and a Transition Road Map.
Future<void> _seedImplementationRow(AppDatabase db) =>
    db.into(db.trackerRows).insert(TrackerRowsCompanion.insert(
          rowId: 'row-1',
          communityId: 'comm-1',
          rowVersion: 3,
          trackerId: const Value('itracker-1'),
          fieldsJson: jsonEncode({
            'row_id': 'row-1',
            'row_version': 3,
            'activity': 'Community dialogue',
            'status': 'ongoing',
            'objective': 'Raise uptake in the ward',
          }),
          updatedAt: DateTime(2026, 8, 1),
        ));

Future<void> _open(WidgetTester tester) async {
  await tester.pumpWidget(const SmartCommrApp());
  await tester.pumpAndSettle();
  await landOnCapture(tester);
  unawaited(getIt<GoRouter>().push('/tool/mon-03'));
  await tester.pumpAndSettle();
}

Future<void> _tap(WidgetTester tester, Finder target) async {
  await tester.ensureVisible(target.first);
  await tester.pumpAndSettle();
  await tester.tap(target.first);
  await tester.pumpAndSettle();
}

void main() {
  setUp(() => getIt.reset());

  testWidgets('/tool/mon-03 opens the Transition Tracker, not the placeholder',
      (tester) async {
    final db = await _boot(tester);
    await _seedTransitionRow(db);
    await _open(tester);

    // Like MON-01, the tool has no renderable document on purpose: `mon03_row_update`
    // is published `mode: system`, so a null `schemaCode` would have shown "coming in
    // phase 18" for ever.
    expect(find.text('Transition Tracker'), findsOneWidget);
    expect(find.text('Hand the register to the WDC'), findsOneWidget);
    expect(find.text('Planned'), findsOneWidget);
  });

  testWidgets('the sheet offers the transition columns, not MON-01\'s',
      (tester) async {
    final db = await _boot(tester);
    await _seedTransitionRow(db);
    await _open(tester);

    await _tap(tester, find.text('Hand the register to the WDC'));

    // Its own two, plus the shared status.
    expect(find.text('Activity date'), findsOneWidget);
    expect(find.text('Follow-up action'), findsOneWidget);
    // And not the other kind's dates. A sheet driven by a literal field map rather
    // than by the config would have offered these and written keys the server's
    // `additionalProperties: false` schema rejects outright.
    expect(find.text('Start date'), findsNothing);
    expect(find.text('End date'), findsNothing);
    // The planning columns, read-only, so the worker knows which row they answer for.
    expect(find.text('Ward development committee'), findsOneWidget);
  });

  testWidgets('an edit queues a delta under mon03_row_update', (tester) async {
    final db = await _boot(tester);
    await _seedTransitionRow(db);
    await _open(tester);

    await _tap(tester, find.text('Hand the register to the WDC'));
    await _tap(tester, find.text('Ongoing'));
    await _tap(tester, find.text('Save update'));

    final carrier = await db.select(db.submissions).getSingle();
    // The code and the tracker uuid have to agree: the server's two handlers refuse
    // each other's ids, so a delta filed under the wrong code returns NOT_FOUND — a
    // needs-attention reason that is untrue and that a worker cannot act on.
    expect(carrier.toolCode, 'mon03_row_update');
    final payload = jsonDecode(carrier.payloadJson) as Map<String, dynamic>;
    expect(payload['tracker'], 'ttracker-1');
    expect(payload['row_version'], 2);
    expect((payload['changes'] as Map)['status'], 'ongoing');
    expect(find.text('Waiting to send'), findsOneWidget);
  });

  testWidgets('MON-01\'s rows are invisible here, and stay in their own tool',
      (tester) async {
    final db = await _boot(tester);
    await _seedTransitionRow(db);
    await _seedImplementationRow(db);
    await _open(tester);

    // One mirror table, two kinds, one community. A read that forgot the kind
    // predicate would list this activity here looking entirely normal — `activity`
    // and `status` exist on both kinds — and an edit would push a mon03 delta at an
    // ImplementationTracker uuid.
    expect(find.text('Hand the register to the WDC'), findsOneWidget);
    expect(find.text('Community dialogue'), findsNothing);
  });
}
