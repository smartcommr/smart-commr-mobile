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
import 'package:smart_commr/features/auth/data/auth_repository.dart';

import '../helpers/boot.dart';

/// The REP-02 vertical slice — the monthly narrative report — against the
/// production document, through the real composition root.
///
/// Ten sections in `sectioned` mode; the two things worth pinning are that the
/// **reporting month is one `YYYY-MM` value** (a `date` with the `month`
/// appearance, not a range showing From/To for a single month) and that the
/// **sign-off is a name, role and date** — never a signature image (W-REP-004, the
/// phase-20 decision the web already took). The prepared-by and sign-off names
/// come from the session user, blanks only, the `completed_by` rule.
Future<AppDatabase> _boot(WidgetTester tester, {String? fullName}) async {
  tester.view.physicalSize = const Size(1200, 4000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);

  await configureReadyDevice();
  final db = getIt<AppDatabase>();

  await db.into(db.formSchemas).insert(FormSchemasCompanion.insert(
        code: 'rep02_monthly',
        version: 1,
        schemaJson: File('test/golden/rendering/documents/rep02_monthly.v1.json')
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
  if (fullName != null) {
    await db.kvPut(
      AuthRepository.sessionUserKey,
      jsonEncode({'id': 'user-1', 'full_name': fullName}),
    );
  }

  await tester.pumpWidget(const SmartCommrApp());
  await tester.pumpAndSettle();
  await landOnCapture(tester);
  return db;
}

Future<void> _openTool(WidgetTester tester, {String? community}) async {
  final query = community == null ? '' : '?community=$community';
  unawaited(getIt<GoRouter>().push('/tool/rep-02$query'));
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

/// The tappable row of the month field (label above, InkWell below).
Finder _monthRow(String label) => find.descendant(
      of: find.ancestor(of: find.text(label), matching: find.byType(Column)).first,
      matching: find.byType(InkWell),
    );

Future<void> _send(WidgetTester tester) async {
  await _tap(tester, find.text('Send'));
  await tester.pump(const Duration(seconds: 5));
  await tester.pumpAndSettle();
}

Future<Submission> _sent(AppDatabase db) => (db.select(db.submissions)
      ..where((t) => t.state.equals(SubmissionState.queued.name))
      ..limit(1))
    .getSingle();

Map<String, dynamic> _payloadOf(Submission row) =>
    jsonDecode(row.payloadJson) as Map<String, dynamic>;

void main() {
  setUp(() => getIt.reset());

  testWidgets('the hub shows the workbook\'s ten sections and no signature pad',
      (tester) async {
    await _boot(tester);
    await _openTool(tester);

    for (final section in [
      'Basic information',
      'Introduction',
      'Program activities',
      'Program performance',
      'Outcomes',
      'Challenges encountered',
      'Lessons learned',
      'Recommendations and next steps',
      'Photos and supporting materials',
      'Sign-off',
    ]) {
      expect(find.text(section), findsWidgets, reason: section);
    }
    expect(find.textContaining('Signature'), findsNothing);
    expect(find.textContaining('signature'), findsNothing);
  });

  testWidgets('the reporting month is one value, picked without a day, and the '
      'names come from the session', (tester) async {
    final db = await _boot(tester, fullName: 'Amina Bello');
    await _openTool(tester);

    await _enter(tester, 'Basic information');
    // Blanks-only prefill from the signed-in user.
    expect(find.text('Amina Bello'), findsOneWidget);
    // One month control, not From/To.
    expect(find.text('From'), findsNothing);
    await _tap(tester, _monthRow('Reporting month'));
    expect(find.byType(CalendarDatePicker), findsNothing);
    await _tap(tester, find.text('September'));
    await _back(tester);

    await _enter(tester, 'Introduction');
    await _type(tester, _textField('Introduction'), 'A month of dialogues.');
    await _back(tester);

    await _enter(tester, 'Sign-off');
    // The same name lands in the sign-off block; the worker can change either.
    expect(find.text('Amina Bello'), findsOneWidget);
    await _back(tester);

    await _send(tester);

    final submission = await _sent(db);
    expect(submission.toolCode, 'rep02_monthly');
    expect(submission.communityId, isNull, reason: 'a project-level month');
    final payload = _payloadOf(submission);
    final basic = payload['basic_info'] as Map<String, dynamic>;
    expect(basic['reporting_month'], '${DateTime.now().year}-09');
    expect(basic['prepared_by_name'], 'Amina Bello');
    expect((payload['sign_off'] as Map<String, dynamic>)['name'], 'Amina Bello');
    expect(payload['introduction'], 'A month of dialogues.');
    expect(payload.containsKey('signature'), isFalse);
  });

  testWidgets('with no session user the name boxes stay blank rather than guessed',
      (tester) async {
    await _boot(tester);
    await _openTool(tester);
    await _enter(tester, 'Basic information');

    final box = tester.widget<TextFormField>(_textField('Prepared by — name').first);
    expect(box.controller?.text ?? box.initialValue ?? '', isEmpty);
    // And an untouched sign-off leaves no empty object behind.
    await _back(tester);
    final db = getIt<AppDatabase>();
    final draft = await (db.select(db.submissions)..limit(1)).getSingle();
    expect(_payloadOf(draft).containsKey('sign_off'), isFalse);
  });

  testWidgets('one activity card round-trips its participant count as a number',
      (tester) async {
    final db = await _boot(tester);
    await _openTool(tester, community: 'community-1');

    await _enter(tester, 'Basic information');
    await _tap(tester, _monthRow('Reporting month'));
    await _tap(tester, find.text('August'));
    await _back(tester);
    await _enter(tester, 'Introduction');
    await _type(tester, _textField('Introduction'), 'Highlights.');
    await _back(tester);

    await _enter(tester, 'Program activities');
    await _tap(tester, find.text('Add Activities'));
    await _type(tester, _textField('Activity'), 'Health workshop');
    await _type(tester, _textField('Participants'), '42');
    await _back(tester);
    await _back(tester);

    await _send(tester);

    final submission = await _sent(db);
    expect(submission.communityId, 'community-1');
    final activities = _payloadOf(submission)['activities'] as List;
    expect(activities, hasLength(1));
    final first = activities.single as Map<String, dynamic>;
    expect(first['activity'], 'Health workshop');
    expect(first['participants'], 42);
  });

  testWidgets('a report with no introduction cannot be sent', (tester) async {
    final db = await _boot(tester);
    await _openTool(tester);
    await _tap(tester, find.text('Send'));
    await tester.pumpAndSettle();

    final queued = await (db.select(db.submissions)
          ..where((t) => t.state.equals(SubmissionState.queued.name)))
        .get();
    expect(queued, isEmpty);
  });
}
