import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:go_router/go_router.dart';
import 'package:smart_commr/app/app.dart';
import 'package:smart_commr/core/constants/submission_state.dart';
import 'package:smart_commr/core/db/app_database.dart';
import 'package:smart_commr/core/services/campaign_crosschecks.dart';

import '../helpers/boot.dart';

/// REP-06's revisit rules (BUILD_PLAN 10.5, M-REP-003, FR-M-051).
///
/// Two rules that pull in opposite directions, which is why they are tested
/// together:
///
/// * **Locked revisit fields must be cleared, not just hidden.** The document
///   already hides them behind `visible_when: revisited eq yes`, so a worker who
///   answers Yes, fills the date, then changes to No sees them disappear — and
///   until now left the date behind in the payload, where the device's own gate
///   read it and refused the record with the explanation pinned to a field the
///   condition had just hidden.
/// * **"Revisit due" must NOT block.** The same/next-day window is programme
///   guidance; the server counts identified against resolved and never looks at a
///   date. A device refusing on it would turn away work the server would take.
const _document = '''
{"type":"object","title":"Revisit Tracking",
 "properties":{
   "implementation_date":{"type":"string"},
   "rows":{"type":"array","items":{
      "type":"object","required":["household_number"],
      "properties":{"household_number":{"type":"string"},
                    "children_absent_count":{"type":"integer"},
                    "revisited":{"type":"string"},
                    "revisit_date":{"type":"string"},
                    "children_immunized_on_revisit":{"type":"integer"}}}}},
 "render":{"contract":"rendering-v1","tool":"REP-06","mode":"sectioned",
  "title":{"en":"Revisit Tracking","ha":""},
  "sections":[
   {"id":"rows","label":{"en":"Households","ha":""},
    "fields":[
     {"id":"rows","widget":"repeatable_group","appearance":"card_list",
      "item_label_field":"household_number","label":{"en":"Households","ha":""},
      "fields":[
        {"id":"household_number","widget":"text",
         "label":{"en":"Household number","ha":""}},
        {"id":"children_absent_count","widget":"integer",
         "label":{"en":"Children absent","ha":""}},
        {"id":"revisited","widget":"yes_no","label":{"en":"Revisited","ha":""}},
        {"id":"revisit_date","widget":"date","label":{"en":"Revisit date","ha":""},
         "visible_when":{"field":"revisited","op":"eq","value":"yes"}},
        {"id":"children_immunized_on_revisit","widget":"integer",
         "label":{"en":"Immunized on revisit","ha":""},
         "visible_when":{"field":"revisited","op":"eq","value":"yes"}}
      ]}]}]}}
''';

Future<void> _open(
  WidgetTester tester, {
  required Map<String, Object?> payload,
  bool enterSection = true,
}) async {
  await configureReadyDevice();
  final db = GetIt.instance<AppDatabase>();
  await db.into(db.formSchemas).insert(FormSchemasCompanion.insert(
        code: 'rep06_noncompliance',
        version: 1,
        schemaJson: _document,
        receivedAt: DateTime.now(),
      ));
  await db.into(db.submissions).insert(SubmissionsCompanion.insert(
        id: '0198f200-0000-7000-8000-0000000000aa',
        toolCode: 'rep06_noncompliance',
        formVersion: 1,
        payloadJson: jsonEncode(payload),
        state: SubmissionState.draft.name,
        capturedAt: DateTime.utc(2026, 8, 3),
        seq: 1,
        updatedAt: DateTime.utc(2026, 8, 3),
      ));

  await tester.pumpWidget(const SmartCommrApp());
  await tester.pumpAndSettle();
  await landOnCapture(tester);
  unawaited(GetIt.instance<GoRouter>().push('/tool/rep-06'));
  await tester.pumpAndSettle();
  if (enterSection) {
    await tester.tap(find.text('Households').last);
    await tester.pumpAndSettle();
  }
}

Future<Map<String, Object?>> _payload() async {
  final db = GetIt.instance<AppDatabase>();
  final row = await db.select(db.submissions).getSingle();
  return jsonDecode(row.payloadJson) as Map<String, Object?>;
}

String _iso(DateTime d) => d.toIso8601String().substring(0, 10);

void main() {
  setUp(() => GetIt.instance.reset());

  testWidgets('turning Revisited back to No clears the revisit answers',
      (tester) async {
    // The whole point of 10.5. Hiding alone leaves the date in the payload, where
    // the cross-check finds it and refuses the record — with the sentence attached
    // to a field the worker can no longer see.
    await _open(tester, payload: {
      'implementation_date': _iso(DateTime.now()),
      'rows': [
        {
          'household_number': '12',
          'revisited': 'yes',
          'revisit_date': '2026-08-04',
          'children_immunized_on_revisit': 2,
        }
      ],
    });

    await tester.tap(find.text('12'));
    await tester.pumpAndSettle();
    // The revisit answers are on screen while Revisited is Yes.
    expect(find.text('Revisit date'), findsOneWidget);

    await tester.tap(find.text('No'));
    await tester.pumpAndSettle();
    expect(find.text('Revisit date'), findsNothing);

    final row = ((await _payload())['rows']! as List).single as Map;
    expect(row.containsKey('revisit_date'), isFalse,
        reason: 'a hidden answer must be cleared, not merely hidden');
    expect(row.containsKey('children_immunized_on_revisit'), isFalse);
    // And the record is therefore clean by the shared rule, rather than refused
    // for something invisible.
    expect(checkNoncompliance(await _payload()), isEmpty);
  });

  testWidgets('a row awaiting a revisit says so, and still submits',
      (tester) async {
    await _open(
      tester,
      enterSection: false,
      payload: {
        'implementation_date': _iso(DateTime.now()),
        'rows': [
          {
            'household_number': '12',
            'children_absent_count': 2,
            'revisited': 'no',
          }
        ],
      },
    );

    await tester.tap(find.text('Households').last);
    await tester.pumpAndSettle();
    // Shown while the round is still running — not gated on Submit having been
    // pressed, because a revisit prompt that waits for Send arrives on the one day
    // it is useless.
    expect(find.text('Revisit due today or tomorrow'), findsOneWidget);

    // Advice, not a blocker: the server counts identified against resolved and
    // never looks at a date, so refusing here would turn away a record it accepts.
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.tap(find.text('Send'));
    await tester.pumpAndSettle();

    final db = GetIt.instance<AppDatabase>();
    final rows = await db.select(db.submissions).get();
    expect(rows.single.state, isNot(SubmissionState.draft.name),
        reason: '"revisit due" must never block a submit');
  });

  testWidgets('past the same/next-day window the wording changes',
      (tester) async {
    await _open(tester, payload: {
      // Found three days ago: the window closed the day after.
      'implementation_date':
          _iso(DateTime.now().subtract(const Duration(days: 3))),
      'rows': [
        {'household_number': '18', 'revisited': 'no'}
      ],
    });

    expect(find.text('Revisit window has passed'), findsOneWidget);
    expect(find.text('Revisit due today or tomorrow'), findsNothing);
  });

  testWidgets('a revisited row is not nagged', (tester) async {
    await _open(tester, payload: {
      'implementation_date': _iso(DateTime.now()),
      'rows': [
        {
          'household_number': '18',
          'revisited': 'yes',
          'revisit_date': '2026-08-04',
        }
      ],
    });

    expect(find.textContaining('Revisit due'), findsNothing);
    expect(find.textContaining('Revisit window'), findsNothing);
  });

  testWidgets('a revisited row with no date is refused, on the date field',
      (tester) async {
    await _open(
      tester,
      enterSection: false,
      payload: {
        'implementation_date': _iso(DateTime.now()),
        'rows': [
          {'household_number': '7', 'revisited': 'yes'}
        ],
      },
    );

    await tester.tap(find.text('Send'));
    await tester.pumpAndSettle();

    final db = GetIt.instance<AppDatabase>();
    expect((await db.select(db.submissions).getSingle()).state,
        SubmissionState.draft.name,
        reason: 'REVISIT_DATE_REQUIRED must block');

    await tester.tap(find.text('Households').last);
    await tester.pumpAndSettle();
    expect(
      find.textContaining(
          'Enter the revisit date for household 7 — it is marked revisited.'),
      findsOneWidget,
    );
  });
}
