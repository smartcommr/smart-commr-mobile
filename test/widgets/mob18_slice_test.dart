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

/// The MOB-18 vertical slice, driven through the REAL composition root against the
/// **production document** from the golden corpus.
///
/// MOB-08's story one component over, and it cost the same: a `ToolDef`, one ARB key
/// and this file. The activity goes through the ordinary review gate, so it is an
/// ordinary capture — one `submissions` row, one `outbox_entries` row, and
/// `PushService` does the rest.
///
/// The one thing genuinely new is the timeline. It is a `date_range`, reserved in the
/// contract since v1 and used by nothing until now, so these tests cover the widget as
/// well as the tool: a month range is **one answer in one property**, which is what
/// lets the control say that an end precedes its start. Two separate fields would each
/// be individually valid and jointly wrong.
///
/// What a supervisor's approval then does with it — append it to the community's
/// Transition Road Map, splitting the range into the grid's two month columns, from
/// where the MON-03 tracker sync picks it up — is the backend's half and is covered
/// there.
Future<AppDatabase> _boot(WidgetTester tester) async {
  tester.view.physicalSize = const Size(1200, 4000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);

  await configureReadyDevice();
  final db = getIt<AppDatabase>();

  await db.into(db.formSchemas).insert(FormSchemasCompanion.insert(
        code: 'mob18_activity',
        version: 1,
        schemaJson: File('test/golden/rendering/documents/mob18_activity.v1.json')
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

  await tester.pumpWidget(const SmartCommrApp());
  await tester.pumpAndSettle();
  await landOnCapture(tester);
  return db;
}

Future<void> _openTool(WidgetTester tester, {String? community}) async {
  final query = community == null ? '' : '?community=$community';
  unawaited(getIt<GoRouter>().push('/tool/mob-18$query'));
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

Future<void> _send(WidgetTester tester) async {
  await _tap(tester, find.text('Send'));
  await tester.pump(const Duration(seconds: 5));
  await tester.pumpAndSettle();
}

/// The tappable row of a month half.
///
/// Not `find.text('From')`: the visible label sits *above* the row that opens the
/// picker, so tapping the word hits nothing. Walking up to the field's own Column and
/// back down to its InkWell is what identifies the half without depending on the order
/// the two are built in.
Finder _monthRow(String label) => find.descendant(
      of: find.ancestor(of: find.text(label), matching: find.byType(Column)).first,
      matching: find.byType(InkWell),
    );

/// Picks a month through the real control: open the half, step the year if asked,
/// tap the month.
Future<void> _pickMonth(
  WidgetTester tester,
  String half,
  String month, {
  int yearSteps = 0,
}) async {
  await _tap(tester, _monthRow(half));
  for (var i = 0; i < yearSteps; i++) {
    await _tap(tester, find.byTooltip('Next year'));
  }
  await _tap(tester, find.text(month));
}

Future<Map<String, dynamic>> _payload(AppDatabase db) async {
  final submission = await (db.select(db.submissions)..limit(1)).getSingle();
  return jsonDecode(submission.payloadJson) as Map<String, dynamic>;
}

void main() {
  setUp(() => getIt.reset());

  testWidgets('the tool renders from the published document', (tester) async {
    await _boot(tester);
    await _openTool(tester, community: 'community-1');

    expect(find.text('Activity'), findsWidgets);
    expect(find.text('Description of action'), findsWidgets);
    expect(find.text('Transition milestone'), findsWidgets);
    expect(find.text('Responsible persons / team'), findsWidgets);
    // The range is one labelled field with two halves, not two fields.
    expect(find.text('Timeline'), findsWidgets);
    expect(find.text('From'), findsWidgets);
    expect(find.text('To'), findsWidgets);
    // And no status: a roadmap row has no such column (MON-03 seeds `planned`).
    expect(find.text('Status'), findsNothing);
  });

  testWidgets('a submitted activity is queued for sync with the right shape',
      (tester) async {
    final db = await _boot(tester);
    await _openTool(tester, community: 'community-1');
    await _type(tester, _textField('Activity'), 'Hand over the cold chain register');
    await _send(tester);

    final submission = await (db.select(db.submissions)..limit(1)).getSingle();
    expect(submission.toolCode, 'mob18_activity');
    expect(submission.formVersion, 1);
    expect(submission.state, SubmissionState.queued.name);
    expect(submission.communityId, 'community-1');

    // One outbox row, so the generic PushService carries it — no second channel.
    final outbox = await db.select(db.outboxEntries).get();
    expect(outbox, hasLength(1));
    expect(outbox.first.submissionId, submission.id);
  });

  testWidgets('the payload carries only the keys the document pins', (tester) async {
    final db = await _boot(tester);
    await _openTool(tester, community: 'community-1');
    await _type(tester, _textField('Activity'), 'Hand over the cold chain register');
    await _send(tester);

    // `additionalProperties: false`, so a stray key is a hard rejection at ingest —
    // and `row_id`/`provenance` are the server's to mint, never a handset's to claim.
    const allowed = {
      'community',
      'activity',
      'description_of_action',
      'transition_milestone',
      'responsible_persons_team',
      'timeline',
    };
    final payload = await _payload(db);
    expect(payload.keys.toSet().difference(allowed), isEmpty);
    expect(payload.containsKey('row_id'), isFalse);
    expect(payload.containsKey('provenance'), isFalse);
    expect(payload.containsKey('timeline_start'), isFalse,
        reason: 'the split into two columns is the server\'s job, not the handset\'s');
  });

  testWidgets('an activity with no name cannot be sent', (tester) async {
    final db = await _boot(tester);
    await _openTool(tester, community: 'community-1');
    await _send(tester);

    // `activity` is required (minLength 1). Filtered on `queued`, because an open
    // draft is a `submissions` row too — the question is whether it was *sent*.
    final queued = await (db.select(db.submissions)
          ..where((t) => t.state.equals(SubmissionState.queued.name)))
        .get();
    expect(queued, isEmpty);
  });

  // --- the timeline, which is the contract's first `date_range` ------------- #

  testWidgets('a month range is one property holding both halves', (tester) async {
    final db = await _boot(tester);
    await _openTool(tester, community: 'community-1');
    await _type(tester, _textField('Activity'), 'Hand over the cold chain register');

    await _pickMonth(tester, 'From', 'September');
    await _pickMonth(tester, 'To', 'November');
    await _send(tester);

    final timeline = (await _payload(db))['timeline'] as Map<String, dynamic>;
    final year = DateTime.now().year;
    expect(timeline['start'], '$year-09');
    expect(timeline['end'], '$year-11');
  });

  testWidgets('the picker asks for a month and never for a day', (tester) async {
    // The reason this is a sibling of `AppDateField` and not a mode of it: a day
    // picker would collect a day the `YYYY-MM` column then discards, and a control
    // that asks for what it throws away is the shape of bug this app keeps hunting.
    await _boot(tester);
    await _openTool(tester, community: 'community-1');

    await _tap(tester, _monthRow('From'));

    expect(find.text('September'), findsOneWidget);
    expect(find.byTooltip('Next year'), findsOneWidget);
    // No day grid, and no OK/Cancel of the platform date picker.
    expect(find.byType(CalendarDatePicker), findsNothing);
  });

  testWidgets('an end before its start is refused on the end half', (tester) async {
    // One answer, so one message — and it sits on the half that is wrong. A worker
    // filling top to bottom passes through this state on the way to a valid one, so
    // it names the problem rather than blocking the write.
    final db = await _boot(tester);
    await _openTool(tester, community: 'community-1');
    await _type(tester, _textField('Activity'), 'Hand over the cold chain register');

    await _pickMonth(tester, 'From', 'November');
    await _pickMonth(tester, 'To', 'September');

    expect(find.textContaining('cannot be before the start month'), findsOneWidget);

    // Correcting it clears the message rather than needing the form reopened.
    await _pickMonth(tester, 'To', 'December');
    expect(find.textContaining('cannot be before the start month'), findsNothing);

    await _send(tester);
    final timeline = (await _payload(db))['timeline'] as Map<String, dynamic>;
    expect(timeline['end'], endsWith('-12'));
  });

  testWidgets('a timeline left alone is simply absent, not two empty strings',
      (tester) async {
    // It is optional in the document, and an object of blanks would reach the plan
    // grid as two columns a worker never filled.
    final db = await _boot(tester);
    await _openTool(tester, community: 'community-1');
    await _type(tester, _textField('Activity'), 'Hand over the cold chain register');
    await _send(tester);

    final payload = await _payload(db);
    expect(payload.containsKey('timeline'), isFalse);
  });
}
