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
import 'package:smart_commr/core/widgets/step_badge.dart';
import 'package:smart_commr/features/capture/presentation/repeatable_card_list.dart';

import '../helpers/boot.dart';

/// MON-02 and MON-04 (M-MON02-010..030, M-MON04-010/020, FR-M-041/042).
///
/// Both documents already rendered on the Phase 3 framework, so nothing here is
/// about whether a field appears. It is about the four things a document cannot
/// say: progress over a fixed grid, a running count over a growing one, a
/// duplicate the worker has to judge, and the two rules the server now rejects
/// records for — which the handset therefore has to catch first.
Future<AppDatabase> _boot(WidgetTester tester) async {
  tester.view.physicalSize = const Size(1200, 6000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);

  await configureReadyDevice();
  final db = getIt<AppDatabase>();
  for (final code in ['mon02_supervision', 'mon04_attendance']) {
    await db.into(db.formSchemas).insert(FormSchemasCompanion.insert(
          code: code,
          version: 1,
          schemaJson:
              File('test/golden/rendering/documents/$code.v1.json').readAsStringSync(),
          receivedAt: DateTime.now(),
        ));
  }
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
  // The 13 focus areas and the two status lists MON-02 binds, plus MON-04's sex
  // list — all already in the mobile seed, seeded here so the cards carry labels.
  const lists = {
    'supervision_focus_areas': [
      ('community_mobilization_process', 'Community mobilization process'),
      ('house_marking', 'House marking'),
      ('team_conduct', 'Team conduct'),
    ],
    'supervision_status': [
      ('done', 'Done'),
      ('not_done', 'Not done'),
      ('not_applicable', 'N/A'),
    ],
    'sex': [('male', 'Male'), ('female', 'Female')],
  };
  for (final entry in lists.entries) {
    for (final (code, label) in entry.value) {
      await db.into(db.optionItems).insert(OptionItemsCompanion.insert(
            listCode: entry.key,
            optionCode: code,
            labelEn: label,
          ));
    }
  }
  return db;
}

Future<void> _open(WidgetTester tester, String route) async {
  await tester.pumpWidget(const SmartCommrApp());
  await tester.pumpAndSettle();
  await landOnCapture(tester);
  unawaited(getIt<GoRouter>().push(route));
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

  // ------------------------------------------------------------------ MON-02 --

  testWidgets('the focus-area grid reports progress, not a count', (tester) async {
    await _boot(tester);
    await _open(tester, '/tool/mon-02');
    await _tap(tester, find.textContaining('Focus areas'));

    // Three preset cards exist before anybody has answered one, which is exactly
    // why a count would be useless here (M-MON02-010).
    expect(find.text('0 of 3 done'), findsOneWidget);

    await _tap(tester, find.text('House marking'));
    await _tap(tester, find.text('Not done'));
    await _tap(tester, find.text('Done').last); // the section's Done button
    await tester.pumpAndSettle();

    expect(find.text('1 of 3 done'), findsOneWidget);
  });

  testWidgets('a card carries its number, and swaps it for a tick when done',
      (tester) async {
    await _boot(tester);
    await _open(tester, '/tool/mon-02');
    await _tap(tester, find.textContaining('Focus areas'));

    // The same trailing badge as the section hub, for the same reason: a
    // chevron on every row says only "this opens". The card list was the last
    // screen imitating the hub that still wore one (M-SYS-041).
    final inList = find.descendant(
      of: find.byType(RepeatableCardList),
      matching: find.byType(StepBadge),
    );
    expect(inList, findsNWidgets(3));
    expect(
      find.descendant(
        of: find.byType(RepeatableCardList),
        matching: find.byIcon(Icons.chevron_right_rounded),
      ),
      findsNothing,
    );
    for (final n in ['1', '2', '3']) {
      expect(
        find.descendant(of: inList, matching: find.text(n)),
        findsOneWidget,
      );
    }

    await _tap(tester, find.text('House marking'));
    await _tap(tester, find.text('Not done'));
    await _tap(tester, find.text('Done').last);
    await tester.pumpAndSettle();

    // Number to tick is a change of shape, not of colour: the finished card no
    // longer shows its number at all.
    expect(
      find.descendant(of: inList, matching: find.byIcon(Icons.check_rounded)),
      findsOneWidget,
    );
    expect(find.descendant(of: inList, matching: find.text('2')), findsNothing);
  });

  testWidgets('Next walks the focus-area cards in order and the sections after them',
      (tester) async {
    await _boot(tester);
    await _open(tester, '/tool/mon-02');
    await _tap(tester, find.textContaining('Focus areas'));

    // Card 1 of 3: Next is primary, Done secondary; Next opens card 2.
    await _tap(tester, find.text('Community mobilization process'));
    expect(find.text('Entry 1'), findsOneWidget);
    expect(find.text('Next'), findsOneWidget);
    await _tap(tester, find.text('Done').first); // the status option, not the button
    await _tap(tester, find.text('Next'));
    expect(find.text('Entry 2'), findsOneWidget);

    // Card 2 → card 3, the last: Done is the only action.
    await _tap(tester, find.text('Not done'));
    await _tap(tester, find.text('Next'));
    expect(find.text('Entry 3'), findsOneWidget);
    expect(find.text('Next'), findsNothing);
    await _tap(tester, find.text('N/A'));
    await _tap(tester, find.text('Done').last);

    // Back on the section: every card answered, and the section's own primary
    // action is Next — the closing section follows without a trip to the hub.
    expect(find.text('3 of 3 done'), findsOneWidget);
    await _tap(tester, find.text('Next'));
    expect(find.text('General comments'), findsOneWidget);
    expect(find.text('Done'), findsOneWidget); // last section: Done, back to the hub
    await _tap(tester, find.text('Done'));
    expect(find.textContaining('sections done'), findsOneWidget);
  });

  testWidgets('a visit that assessed nothing cannot be sent, and says why',
      (tester) async {
    final db = await _boot(tester);
    await _open(tester, '/tool/mon-02');

    // Try to send. Errors surface after an attempt, by design — the point is
    // that the attempt is refused *and explained*, not that a fresh form is
    // covered in red.
    await _tap(tester, find.text('Send'));

    // Nothing queued: the rule the server now rejects for is caught here first,
    // so the worker is not told hours later.
    final queued = await (db.select(db.submissions)
          ..where((t) => t.state.equals(SubmissionState.queued.name)))
        .get();
    expect(queued, isEmpty);

    // And the reason is on screen where the grid is. A rule the gate counts but
    // no screen renders is the Phase 7 / Phase 8 bug, twice over.
    await _tap(tester, find.textContaining('Focus areas'));
    expect(
      find.textContaining('at least one focus area'),
      findsWidgets,
      reason: 'the blocker must be visible, not just counted',
    );
  });

  testWidgets('a sent visit opens its report with the strip computed locally',
      (tester) async {
    final db = await _boot(tester);
    await db.into(db.submissions).insert(SubmissionsCompanion.insert(
          id: 'visit-1',
          toolCode: 'mon02_supervision',
          formVersion: 1,
          payloadJson: jsonEncode({
            'community': 'comm-1',
            'visit_date': '2026-07-20',
            'supervisors': 'Amina Bello',
            'general_comments': 'Team arrived late twice.',
            'focus_areas': [
              {
                'area': 'community_mobilization_process',
                'status': 'done',
                'observations': 'Announcer active',
              },
              {
                'area': 'house_marking',
                'status': 'not_done',
                'follow_up_action': 'Re-brief the marking team',
              },
              {'area': 'team_conduct', 'status': ''},
            ],
          }),
          state: SubmissionState.synced.name,
          capturedAt: DateTime(2026, 7, 20),
          seq: 1,
          updatedAt: DateTime(2026, 7, 20),
          communityId: const Value('comm-1'),
        ));

    await _open(tester, '/supervision-report/visit-1');

    // `compliance` and `open_follow_ups` are derived in the server's serializer
    // and travel on no pull stream, so the arithmetic is the thing being mirrored.
    expect(find.text('Visit report'), findsOneWidget);
    expect(find.text('Done'), findsWidgets);
    expect(find.text('Re-brief the marking team'), findsWidgets);
    // An unassessed area is named rather than left to be inferred from three
    // numbers that do not add up to the grid.
    expect(find.textContaining('was not assessed'), findsOneWidget);
    expect(find.textContaining('Team arrived late twice'), findsOneWidget);
  });

  // ------------------------------------------------------------------ MON-04 --

  testWidgets('the attendee list carries a running count', (tester) async {
    final db = await _boot(tester);
    await _open(tester, '/tool/mon-04');
    await _tap(tester, find.textContaining('Attendees'));

    // `repeatableCount` says "None yet" at zero, which is the honest reading of
    // an attendance sheet nobody has signed.
    expect(find.text('None yet'), findsOneWidget);

    // Two attendees on the sheet, and the badge says two — the figure a
    // registration desk reads against the paper as it goes (M-MON04-010). A
    // growing list counts; a fixed grid reports progress instead.
    //
    // The tool's own draft is cleared first, and the seeded one is stamped `now`.
    // `openDraft` returns the most recently updated draft for the tool, so an
    // earlier version of this test — which used a fixed `DateTime(2026, 8, 2)` —
    // passed only while that date was still in the future and started failing the
    // morning it arrived. A fixture that depends on the wall clock is a test that
    // is scheduled to break.
    await (db.delete(db.submissions)
          ..where((t) => t.toolCode.equals('mon04_attendance')))
        .go();
    await db.into(db.submissions).insert(SubmissionsCompanion.insert(
          id: 'draft-count',
          toolCode: 'mon04_attendance',
          formVersion: 1,
          payloadJson: jsonEncode({
            'activity_title': 'Ward dialogue',
            'attendees': [
              {'full_name': 'Amina Bello', 'phone': '08031112222'},
              {'full_name': 'Musa Sani', 'phone': '08034445555'},
            ],
          }),
          state: SubmissionState.draft.name,
          capturedAt: DateTime.now(),
          seq: 0,
          updatedAt: DateTime.now(),
          projectId: const Value('project-1'),
        ));
    getIt<GoRouter>().pop();
    await tester.pumpAndSettle();
    await _open(tester, '/tool/mon-04');
    await _tap(tester, find.textContaining('Attendees'));
    expect(find.text('2 entries'), findsOneWidget);
  });

  testWidgets('a second attendee with the same name and phone is flagged, not refused',
      (tester) async {
    final db = await _boot(tester);
    // Seeded directly: the point under test is the notice, not the typing.
    await db.into(db.submissions).insert(SubmissionsCompanion.insert(
          id: 'draft-1',
          toolCode: 'mon04_attendance',
          formVersion: 1,
          payloadJson: jsonEncode({
            'activity_title': 'Ward dialogue',
            'attendees': [
              {'full_name': 'Amina Bello', 'phone': '08031112222'},
              {'full_name': 'Amina Bello', 'phone': '0803 111 2222'},
            ],
          }),
          state: SubmissionState.draft.name,
          capturedAt: DateTime(2026, 8, 1),
          seq: 0,
          updatedAt: DateTime(2026, 8, 1),
          projectId: const Value('project-1'),
        ));

    await _open(tester, '/tool/mon-04');
    await _tap(tester, find.textContaining('Attendees'));
    // The *second* card is the one that carries the notice.
    await _tap(tester, find.text('Amina Bello').last);

    // Matched on digits, so spacing does not hide it — the same key the server's
    // `dedup_key` uses.
    expect(find.textContaining('already on this sheet'), findsOneWidget);
    // A warning, never a block: two people at a venue can share a name, and a
    // phone is often the household's. Only the person there can tell.
    expect(find.textContaining('Keep both only if'), findsOneWidget);
  });

  testWidgets('an attendee card with details but no name blocks on that card',
      (tester) async {
    final db = await _boot(tester);
    await db.into(db.submissions).insert(SubmissionsCompanion.insert(
          id: 'draft-1',
          toolCode: 'mon04_attendance',
          formVersion: 1,
          payloadJson: jsonEncode({
            'activity_title': 'Ward dialogue',
            'attendees': [
              {'full_name': '', 'phone': '08031112222', 'organization': 'PHC'},
            ],
          }),
          state: SubmissionState.draft.name,
          capturedAt: DateTime(2026, 8, 1),
          seq: 0,
          updatedAt: DateTime(2026, 8, 1),
          projectId: const Value('project-1'),
        ));

    await _open(tester, '/tool/mon-04');
    await _tap(tester, find.textContaining('Attendees'));

    // Surfaced after an attempt, and — the part that matters — surfaced **on the
    // card it blames**, because a tool rule on a child field lands on one card.
    // A rule counted by the gate and rendered by nothing is the defect Phase 7
    // and Phase 8 each shipped once.
    getIt<GoRouter>().pop();
    await tester.pumpAndSettle();
    await _tap(tester, find.text('Send'));
    await _tap(tester, find.textContaining('Attendees'));

    expect(find.textContaining('full name'), findsWidgets);
  });

  // --------------------------------------------------------------------------
  // MON-04's paper path (M-MON04-030). The card that reaches it was shipped
  // untested and turned out not to render at all on a device — this is the test
  // that should have existed first.
  // --------------------------------------------------------------------------

  testWidgets('naming the session reveals the way into the paper path',
      (tester) async {
    final db = await _boot(tester);
    await db.into(db.submissions).insert(SubmissionsCompanion.insert(
          id: 'draft-paper',
          toolCode: 'mon04_attendance',
          formVersion: 1,
          payloadJson: jsonEncode({'activity_title': 'Ward dialogue'}),
          state: SubmissionState.draft.name,
          capturedAt: DateTime.now(),
          seq: 0,
          updatedAt: DateTime.now(),
          projectId: const Value('project-1'),
        ));

    await _open(tester, '/tool/mon-04');
    await _tap(tester, find.textContaining('Session'));

    // Hung off `activity_title` because that is the one header the server
    // requires: a sheet cannot be photographed before the thing it is a sheet
    // *for* has a name.
    expect(find.text('Signed on paper instead?'), findsOneWidget);
  });

  testWidgets('the paper path is offered even before the session is named, and '
      'says what it needs', (tester) async {
    await _boot(tester);
    await _open(tester, '/tool/mon-04');
    await _tap(tester, find.textContaining('Session'));

    // Present from the start. Gating it on the typed title is what broke it on a
    // handset: a form autosaves text silently, so nothing rebuilds while the
    // worker types and the card never appeared at all.
    expect(find.text('Signed on paper instead?'), findsOneWidget);

    await _tap(tester, find.text('Signed on paper instead?'));

    // Refused with a reason rather than doing nothing — and the camera screen
    // is not opened.
    expect(find.textContaining('Give the session a name first'), findsOneWidget);
    expect(find.text('Paper attendance sheet'), findsNothing);
  });

  testWidgets('a planned session with no plan row picked is refused before the camera',
      (tester) async {
    // The payment sheet's twin (norm-dev, 2026-09-23): the server refuses a planned
    // source with no row, and a photograph queued that way can never be handed in.
    final db = await _boot(tester);
    await db.into(db.submissions).insert(SubmissionsCompanion.insert(
          id: 'draft-unanchored',
          toolCode: 'mon04_attendance',
          formVersion: 1,
          payloadJson: jsonEncode({'activity_title': 'Ward dialogue', 'activity_source_kind': 'action_plan'}),
          state: SubmissionState.draft.name,
          capturedAt: DateTime.now(),
          seq: 0,
          updatedAt: DateTime.now(),
          projectId: const Value('project-1'),
        ));

    await _open(tester, '/tool/mon-04');
    await _tap(tester, find.textContaining('Session'));
    await _tap(tester, find.text('Signed on paper instead?'));

    expect(find.textContaining('Pick the plan activity this sheet is for'), findsOneWidget);
    expect(find.text('Paper attendance sheet'), findsNothing);
  });
}
