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
import 'package:smart_commr/core/constants/tools.dart';
import 'package:smart_commr/core/db/app_database.dart';

import 'package:smart_commr/core/media/attendance_sheet_queue.dart';

import '../helpers/boot.dart';

/// The REP-03 vertical slice — the payment sheet — against the production
/// document, through the real composition root.
///
/// The sheet is shaped like the attendance sheet on purpose, because the server
/// **validates one against the other** (W-REP-013): every payee must be on the
/// attendance for that activity, and there may not be more payees than attendees. So
/// the two behaviours worth pinning are the ones that decide whether that check
/// passes:
///
///   * the **same plan-row picker** REP-05 and MON-04 v2 use, so the activity the
///     sheet names is the activity the attendance names — matched on the row id;
///   * the **prefill from the attendance this device captured**, so the names are
///     byte-identical to the ones the server matches against rather than retyped.
///
/// Plus the two field rules the server also enforces, so a worker is told at the
/// venue rather than hours later: a NUBAN is ten digits, an amount is whole naira.
Future<AppDatabase> _boot(WidgetTester tester, {bool withAttendance = true}) async {
  tester.view.physicalSize = const Size(1200, 4000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);

  await configureReadyDevice();
  final db = getIt<AppDatabase>();

  for (final code in ['rep03_payment', 'mon04_attendance']) {
    final file = code == 'mon04_attendance'
        ? 'test/golden/rendering/documents/mon04_attendance.v2.json'
        : 'test/golden/rendering/documents/rep03_payment.v1.json';
    await db.into(db.formSchemas).insert(FormSchemasCompanion.insert(
          code: code,
          version: code == 'mon04_attendance' ? 2 : 1,
          schemaJson: File(file).readAsStringSync(),
          receivedAt: DateTime.now(),
        ));
  }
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
  // The option lists the header binds, as the reference pull would have delivered
  // them (the seed loader does not run under the test harness).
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
          'end_date': '2026-09-10',
        }),
        updatedAt: DateTime(2026, 9, 1),
      ));

  if (withAttendance) {
    // The attendance this device captured for that plan row — a queued submission,
    // which is what a worker filing the payment sheet minutes later actually has.
    await db.into(db.submissions).insert(SubmissionsCompanion.insert(
          id: 'attendance-uuid-1',
          toolCode: 'mon04_attendance',
          formVersion: 2,
          payloadJson: jsonEncode({
            'community': 'community-1',
            'activity_source_kind': 'action_plan',
            'activity_source_id': 'row-1',
            'activity_title': 'Household sensitisation drive',
            'attendees': [
              {'full_name': 'Aisha Bello', 'sex': 'female', 'phone': '08031234567', 'designation': 'WDC chair', 'signature_present': true},
              {'full_name': 'Musa Yusuf', 'sex': 'male', 'phone': '08039876543', 'designation': 'Mobilizer', 'signature_present': true},
            ],
          }),
          state: SubmissionState.queued.name,
          projectId: const Value('project-1'),
          communityId: const Value('community-1'),
          capturedAt: DateTime(2026, 9, 10, 9, 0),
          updatedAt: DateTime(2026, 9, 10, 9, 0),
          seq: 1,
        ));
  }

  await tester.pumpWidget(const SmartCommrApp());
  await tester.pumpAndSettle();
  await landOnCapture(tester);
  return db;
}

Future<void> _openTool(WidgetTester tester, {String? community}) async {
  final query = community == null ? '' : '?community=$community';
  unawaited(getIt<GoRouter>().push('/tool/rep-03$query'));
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

/// Seed the tool's own draft with payees already on it.
///
/// The card list starts empty and a card's fields only exist once it is opened, so a
/// test about a *field rule* seeds the row rather than driving Add — the point under
/// test is the blocker, not the typing (the MON-04 duplicate-notice test's shape).
Future<void> _seedDraft(AppDatabase db, List<Map<String, dynamic>> payees, {Map<String, dynamic> header = const {}}) async {
  await (db.delete(db.submissions)..where((t) => t.toolCode.equals('rep03_payment'))).go();
  await db.into(db.submissions).insert(SubmissionsCompanion.insert(
        id: 'payment-draft-1',
        toolCode: 'rep03_payment',
        formVersion: 1,
        payloadJson: jsonEncode({
          'community': 'community-1',
          'activity_source_kind': 'action_plan',
          'activity_source_id': 'row-1',
          'activity_title': 'Household sensitisation drive',
          'payees': payees,
          ...header,
        }..removeWhere((_, value) => value == null)),
        state: SubmissionState.draft.name,
        capturedAt: DateTime.now(),
        updatedAt: DateTime.now(),
        seq: 0,
        projectId: const Value('project-1'),
        communityId: const Value('community-1'),
      ));
}

/// A page already photographed for this activity, as the paper route leaves it:
/// a media row anchored to the same tracker row, bound for one of the two park
/// endpoints. Written directly rather than through the queue because the vault
/// would want real bytes on a real disk, and nothing under test reads them.
Future<void> _seedPhotographedSheet(
  AppDatabase db, {
  required String parkPath,
  String sha = 'sha-page-1',
  String rowId = 'row-1',
}) =>
    db.into(db.mediaIndexEntries).insert(MediaIndexEntriesCompanion.insert(
          sha256: sha,
          path: 'vault/$sha.jpg',
          kind: kMediaKindPhoto,
          uploadState: MediaUploadState.pending,
          bytes: 317503,
          createdAt: DateTime.now(),
          contextJson: Value(jsonEncode({
            'activity_title': 'Household sensitisation drive',
            'community': 'community-1',
            'activity_source': 'action_plan',
            'activity_row_id': rowId,
            kParkPathKey: parkPath,
            kBundleKey: 'bundle-1',
            kPageKey: 1,
          })),
        ));

Future<List<Submission>> _queued(AppDatabase db, {String tool = 'rep03_payment'}) =>
    (db.select(db.submissions)
          ..where((t) => t.state.equals(SubmissionState.queued.name))
          ..where((t) => t.toolCode.equals(tool)))
        .get();

Map<String, dynamic> _payloadOf(Submission row) =>
    jsonDecode(row.payloadJson) as Map<String, dynamic>;

void main() {
  setUp(() => getIt.reset());

  test('the payment sheet is a Reporting tool, beside the attendance it is checked against', () {
    final reporting = toolsIn(ToolCategory.reporting).map((t) => t.code).toList();

    expect(reporting, contains('REP-03'));
    // Attendance moved here too (2026-09-09): the sheet is the means of
    // verification an activity report cites and the sheet a payment is validated
    // against, so all three live in one section.
    expect(reporting, contains('MON-04'));
    expect(toolsIn(ToolCategory.monitoring).map((t) => t.code), isNot(contains('MON-04')));
  });

  testWidgets('the payees are copied from the attendance captured for this activity',
      (tester) async {
    final db = await _boot(tester);
    await _openTool(tester, community: 'community-1');
    await _enter(tester, 'Activity');

    await _tap(tester, find.text('Action Plan (MOB-08)'));
    await _tap(tester, find.text('Household sensitisation drive'));
    await _back(tester);

    await _enter(tester, 'Payees');
    // The offer names the count, so the worker knows what they are about to add.
    expect(find.text("From this activity's attendance"), findsOneWidget);
    await _tap(tester, find.text('Add 2 from attendance'));
    await _back(tester);
    await _send(tester);

    final payload = _payloadOf((await _queued(db)).single);
    expect(payload['activity_source_kind'], 'action_plan');
    expect(payload['activity_source_id'], 'row-1');
    final payees = (payload['payees'] as List).cast<Map<String, dynamic>>();
    expect(payees.map((p) => p['full_name']), ['Aisha Bello', 'Musa Yusuf']);
    // Names and phones copied exactly — that is what makes the server's match
    // succeed rather than reject over a spelling.
    expect(payees.first['phone'], '08031234567');
    expect(payees.first['designation'], 'WDC chair');
    // The attendance sheet holds no bank details, and inventing a zero amount would
    // look like a decision somebody made.
    expect(payees.first.containsKey('account_number'), isFalse);
    expect(payees.first.containsKey('amount'), isFalse);
  });

  testWidgets('with no attendance on this device the worker is told, not blocked',
      (tester) async {
    await _boot(tester, withAttendance: false);
    await _openTool(tester, community: 'community-1');
    await _enter(tester, 'Activity');
    await _tap(tester, find.text('Action Plan (MOB-08)'));
    await _tap(tester, find.text('Household sensitisation drive'));
    await _back(tester);

    await _enter(tester, 'Payees');
    expect(
      find.textContaining('No attendance captured on this device'),
      findsOneWidget,
      reason: 'another device may hold it — the handset must not refuse the sheet',
    );
    // No offer to accept, and specifically not the prefill's own action — the card
    // list's "Add Payees" is still there, because the sheet is still fileable.
    expect(find.textContaining('from attendance'), findsNothing);
    expect(find.text('Add Payees'), findsOneWidget);
  });

  group('the paper route answers the payees section', () {
    // Reported from a handset on 2026-09-23. A worker photographed the payment
    // sheet, took the route whose own explainer says "You do not need to enter
    // the payees here" — and then could not get past Payees, because
    // `minItems: 1` is the server's rule for the *typed* route and nothing on
    // this screen knew the other route had been taken. There was no way out of
    // the form either: the payees rule can never be satisfied by somebody who
    // deliberately did not type them.

    testWidgets('a photographed sheet says so where the error is, and offers the '
        'way out', (tester) async {
      final db = await _boot(tester);
      await _seedDraft(db, []);
      await _seedPhotographedSheet(db, parkPath: kParkPaymentSheet);
      await _openTool(tester, community: 'community-1');
      await _enter(tester, 'Activity');

      // Where the invitation used to be: it is not an invitation any more, it is
      // a receipt with the exit beside it.
      expect(find.text('Paid on a paper sheet?'), findsNothing);
      expect(find.textContaining('Payment sheet photographed'), findsOneWidget);
      expect(find.text('Close this form'), findsOneWidget);
      expect(find.text('Add another page'), findsOneWidget);
      await _back(tester);

      // And inside Payees, directly above the list the red error sits under —
      // with the exit, because that screen's own requirement is real for the
      // typed route and unreachable for this one. A worker standing under "Add
      // at least 1" with no way out is the state this whole card exists to end.
      await _enter(tester, 'Payees');
      expect(find.textContaining('nothing left to fill in here'), findsOneWidget);
      expect(find.text('Close this form'), findsOneWidget);
      // The prefill's own prompt is gone — it would be offering to type what
      // finance is about to read off the photograph.
      expect(find.textContaining('No attendance captured on this device'), findsNothing);
    });

    testWidgets('the exit is on the payees screen too, and it works from there',
        (tester) async {
      // The screen the report came from: a red "Add at least 1" over a card
      // saying there is nothing left to fill in. Whichever of the two a worker
      // is reading, the way out has to be in reach.
      final db = await _boot(tester);
      await _seedDraft(db, []);
      await _seedPhotographedSheet(db, parkPath: kParkPaymentSheet);
      await _openTool(tester, community: 'community-1');
      await _enter(tester, 'Payees');

      await _tap(tester, find.text('Close this form'));
      await _tap(tester, find.text('Close this form').last);

      final drafts = await (db.select(db.submissions)
            ..where((t) => t.toolCode.equals('rep03_payment')))
          .get();
      expect(drafts, isEmpty);
    });

    testWidgets('closing the form discards the draft and leaves', (tester) async {
      final db = await _boot(tester);
      await _seedDraft(db, []);
      await _seedPhotographedSheet(db, parkPath: kParkPaymentSheet);
      await _openTool(tester, community: 'community-1');
      await _enter(tester, 'Activity');

      await _tap(tester, find.text('Close this form'));
      // Confirmed first: the typed answers go, and the dialog says so.
      expect(find.textContaining('the photographed sheet is the record'),
          findsOneWidget);
      await _tap(tester, find.text('Close this form').last);

      final drafts = await (db.select(db.submissions)
            ..where((t) => t.toolCode.equals('rep03_payment')))
          .get();
      expect(drafts, isEmpty, reason: 'the photograph is the record, not this');
      // The photograph is untouched — it is the thing being handed in.
      expect(await db.select(db.mediaIndexEntries).get(), hasLength(1));
    });

    testWidgets('an attendance on paper is not "capture the attendance first"',
        (tester) async {
      // The third state this card used to collapse into one blunt message. The
      // payees still have to be typed — but the attendance *was* captured, on
      // this phone, and its names are extracted server-side, so there is nothing
      // here to copy and nothing capturing it again would fix.
      final db = await _boot(tester, withAttendance: false);
      await _seedPhotographedSheet(db, parkPath: kParkAttendanceSheet);
      await _openTool(tester, community: 'community-1');
      await _enter(tester, 'Activity');
      await _tap(tester, find.text('Action Plan (MOB-08)'));
      await _tap(tester, find.text('Household sensitisation drive'));
      await _back(tester);

      await _enter(tester, 'Payees');
      expect(find.textContaining('was photographed, not typed'), findsOneWidget);
      expect(find.textContaining('No attendance captured on this device'), findsNothing);
      // Still fileable by typing — this is information, not a refusal.
      expect(find.text('Add Payees'), findsOneWidget);
    });
  });

  testWidgets('the paper path is offered, and says what it needs first', (tester) async {
    await _boot(tester);
    await _openTool(tester, community: 'community-1');
    await _enter(tester, 'Activity');

    // Present from the start, never gated on the typed title: a form autosaves text
    // silently, so nothing rebuilds while the worker types and a card that waited for
    // a value would never appear at all (MON-04 shipped that bug once).
    expect(find.text('Paid on a paper sheet?'), findsOneWidget);

    // At the foot of the section, below the last header field (asked for
    // 2026-09-23) — it used to sit under `activity_title`, in the middle of a
    // header still being filled in, and once it became the photographed receipt
    // that buried the only way out of the form.
    expect(
      tester.getTopLeft(find.text('Paid on a paper sheet?')).dy,
      greaterThan(tester.getTopLeft(find.text('End date')).dy),
    );

    await _tap(tester, find.text('Paid on a paper sheet?'));

    // Refused with a reason rather than doing nothing — the community is what finance
    // matches the sheet against, so a photograph without it could not be checked.
    expect(find.textContaining('Choose the activity first'), findsOneWidget);
    expect(find.text('Paper payment sheet'), findsNothing);
  });

  testWidgets('with the activity chosen the paper path opens the capture screen',
      (tester) async {
    final db = await _boot(tester);
    await _seedDraft(db, []);
    await _openTool(tester, community: 'community-1');
    await _enter(tester, 'Activity');

    await _tap(tester, find.text('Paid on a paper sheet?'));

    expect(find.text('Paper payment sheet'), findsOneWidget);
    // The words on the empty state are the payment sheet's own. They were the
    // attendance sheet's until this test caught it, which promised the wrong person
    // would enter it — finance types a page of account numbers, not any reviewer.
    expect(find.textContaining('finance will enter it'), findsOneWidget);
    expect(find.text('Photograph the sheet'), findsOneWidget);
  });

  // Reported from norm-dev on 2026-09-23: a sheet photographed with "Action plan"
  // chosen and no row picked (the picker was empty) was refused at hand-in, with
  // the missing row frozen into the queued photograph — so it could never be sent.
  testWidgets('a planned activity with no row picked is refused before the camera',
      (tester) async {
    final db = await _boot(tester);
    await _seedDraft(db, [], header: {'activity_source_id': null});
    await _openTool(tester, community: 'community-1');
    await _enter(tester, 'Activity');

    await _tap(tester, find.text('Paid on a paper sheet?'));

    expect(find.textContaining('Pick the plan activity this sheet is for'), findsOneWidget);
    expect(find.text('Paper payment sheet'), findsNothing);
  });

  testWidgets('an unplanned activity needs no row and opens the camera', (tester) async {
    final db = await _boot(tester);
    await _seedDraft(db, [], header: {'activity_source_kind': 'unplanned', 'activity_source_id': null});
    await _openTool(tester, community: 'community-1');
    await _enter(tester, 'Activity');

    await _tap(tester, find.text('Paid on a paper sheet?'));

    expect(find.text('Paper payment sheet'), findsOneWidget);
  });

  testWidgets('a five-digit account number is refused on the card it belongs to',
      (tester) async {
    final db = await _boot(tester);
    await _seedDraft(db, [
      {'full_name': 'Aisha Bello', 'account_number': '12345', 'amount': 4500},
    ]);
    await _openTool(tester, community: 'community-1');
    // Send first: an issue is *counted* on every keystroke and *rendered* once the
    // worker has asked to submit, so a half-typed number is not scolded mid-entry.
    await _tap(tester, find.text('Send'));
    await _enter(tester, 'Payees');
    await _tap(tester, find.text('Aisha Bello'));

    expect(find.textContaining('exactly 10 digits'), findsWidgets);

    await _type(tester, _textField('Account number'), '0123456789');
    expect(find.textContaining('exactly 10 digits'), findsNothing);
  });

  testWidgets('a blank account number is allowed — finance completes the bank details',
      (tester) async {
    final db = await _boot(tester);
    await _seedDraft(db, [
      {'full_name': 'Aisha Bello', 'phone': '08031234567', 'amount': 4500},
    ]);
    await _openTool(tester, community: 'community-1');
    await _enter(tester, 'Payees');
    await _tap(tester, find.text('Aisha Bello'));

    // A worker who does not hold the bank details must still be able to file who
    // was paid; the web tool completes them.
    expect(find.text('A NUBAN account number is exactly 10 digits.'), findsNothing);
    await _back(tester);
    await _back(tester);
    await _send(tester);

    final payload = _payloadOf((await _queued(db)).single);
    expect((payload['payees'] as List).single['full_name'], 'Aisha Bello');
  });

  testWidgets('switching to an unplanned activity drops the row id at submit',
      (tester) async {
    final db = await _boot(tester);
    await _seedDraft(db, [
      {'full_name': 'Aisha Bello', 'amount': 4500},
    ]);
    await _openTool(tester, community: 'community-1');
    await _enter(tester, 'Activity');

    await _tap(tester, find.text('Unplanned activity'));
    expect(find.text("From this community's plan"), findsNothing);
    await _back(tester);
    await _send(tester);

    final payload = _payloadOf((await _queued(db)).single);
    expect(payload['activity_source_kind'], 'unplanned');
    expect(payload.containsKey('activity_source_id'), isFalse,
        reason: 'skip logic clears an answer its condition hid (contract §6)');
    // The title the plan row filled in is the worker's to keep.
    expect(payload['activity_title'], 'Household sensitisation drive');
  });
}
