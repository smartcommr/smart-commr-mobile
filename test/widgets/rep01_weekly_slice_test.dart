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
import 'package:smart_commr/core/utils/app_dates.dart';

import '../helpers/boot.dart';

/// The REP-01 vertical slice — the weekly field report — driven through the REAL
/// composition root against the **production document** from the golden corpus.
///
/// Phase 17's bill again: a `ToolDef`, one ARB key, a vendored document and this
/// file. The report goes through Reports Studio rather than the generic review
/// queue, but that is the server's business (sync contract §7.12); on the handset
/// it is an ordinary capture — one `submissions` row, one `outbox_entries` row.
///
/// What is new is the **week**. `date_range` gained a `week` appearance whose
/// control picks one ISO week in a tap and writes its Monday and Sunday as full
/// dates, so the payload is a plain range the server never has to parse a
/// `YYYY-Www` out of. And the community is **optional**: a weekly report is a
/// project-level document, and a blank community is a project-wide week, not a
/// record filed into nowhere.
Future<AppDatabase> _boot(WidgetTester tester) async {
  tester.view.physicalSize = const Size(1200, 4000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);

  await configureReadyDevice();
  final db = getIt<AppDatabase>();

  await db.into(db.formSchemas).insert(FormSchemasCompanion.insert(
        code: 'rep01_weekly',
        version: 1,
        schemaJson: File('test/golden/rendering/documents/rep01_weekly.v1.json')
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
  unawaited(getIt<GoRouter>().push('/tool/rep-01$query'));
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

/// The tappable row of the week field — the label sits above the row that opens
/// the picker, so tapping the words hits nothing (the phase-17 finder lesson).
Finder _weekRow() => find.descendant(
      of: find.ancestor(of: find.text('Period (week)'), matching: find.byType(Column)).first,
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

DateTime get _thisMonday => AppDates.isoWeekStart(DateTime.now());

void main() {
  setUp(() => getIt.reset());

  testWidgets('the tool renders from the published document, period already set',
      (tester) async {
    await _boot(tester);
    await _openTool(tester);

    expect(find.text('Period (week)'), findsWidgets);
    expect(find.text('Summary of activities'), findsWidgets);
    expect(find.text('Means of verification (MOV)'), findsWidgets);
    expect(find.text('Recommendations for next week'), findsWidgets);
    // No box for the author: `prepared_by` is the session user, server-side.
    expect(find.text('Prepared by'), findsNothing);
    // The period defaults to this week, readable, not two ISO dates.
    expect(find.textContaining('Week ${AppDates.isoWeek(_thisMonday).week}'), findsOneWidget);
  });

  testWidgets('a report with no community is sent as a project-level week',
      (tester) async {
    final db = await _boot(tester);
    await _openTool(tester);
    await _type(tester, _textField('Summary of activities'), 'Three dialogues and a market walk');
    await _send(tester);

    final submission = await _sent(db);
    expect(submission.toolCode, 'rep01_weekly');
    expect(submission.formVersion, 1);
    // Blank community means project-wide, and nothing invented one.
    expect(submission.communityId, isNull);
    final payload = _payloadOf(submission);
    expect(payload.containsKey('community'), isFalse);
    expect(payload['summary_of_activities'], 'Three dialogues and a market walk');

    // One outbox row, so the generic PushService carries it — no second channel.
    final outbox = await db.select(db.outboxEntries).get();
    expect(outbox, hasLength(1));
    expect(outbox.first.submissionId, submission.id);
  });

  testWidgets('the prefilled week is this ISO week, Monday to Sunday as full dates',
      (tester) async {
    final db = await _boot(tester);
    await _openTool(tester);
    await _type(tester, _textField('Summary of activities'), 'Three dialogues');
    await _send(tester);

    final period = _payloadOf(await _sent(db))['period'] as Map<String, dynamic>;
    final start = AppDates.parseIsoDate(period['start'] as String?)!;
    final end = AppDates.parseIsoDate(period['end'] as String?)!;
    expect(start.weekday, DateTime.monday);
    expect(end.difference(start).inDays, 6);
    expect(start, _thisMonday);
    // A plain range: nothing here says "W35", the server does not have to parse one.
    expect(period.keys.toSet(), {'start', 'end'});
  });

  testWidgets('the week picker steps a week back in one tap and never shows a day',
      (tester) async {
    final db = await _boot(tester);
    await _openTool(tester);
    await _type(tester, _textField('Summary of activities'), 'Last week, filed late');

    await _tap(tester, _weekRow());
    // A stepper, not a calendar: last week's report is the common case.
    expect(find.byType(CalendarDatePicker), findsNothing);
    expect(find.byTooltip('Previous week'), findsOneWidget);
    await _tap(tester, find.byTooltip('Previous week'));
    await _tap(tester, find.text('Choose this week'));
    await _send(tester);

    final period = _payloadOf(await _sent(db))['period'] as Map<String, dynamic>;
    expect(AppDates.parseIsoDate(period['start'] as String?),
        _thisMonday.subtract(const Duration(days: 7)));
    expect(AppDates.parseIsoDate(period['end'] as String?),
        _thisMonday.subtract(const Duration(days: 1)));
  });

  testWidgets('starting from a community files the report under it', (tester) async {
    final db = await _boot(tester);
    await _openTool(tester, community: 'community-1');
    await _type(tester, _textField('Summary of activities'), 'One community, one week');
    await _send(tester);

    final submission = await _sent(db);
    expect(submission.communityId, 'community-1');
    expect(_payloadOf(submission)['community'], 'community-1');
  });

  testWidgets('a report with no summary cannot be sent', (tester) async {
    final db = await _boot(tester);
    await _openTool(tester);
    await _tap(tester, find.text('Send'));
    await tester.pumpAndSettle();

    // `summary_of_activities` is required (minLength 1). Filtered on `queued`,
    // because an open draft is a `submissions` row too.
    final queued = await (db.select(db.submissions)
          ..where((t) => t.state.equals(SubmissionState.queued.name)))
        .get();
    expect(queued, isEmpty);
  });
}
