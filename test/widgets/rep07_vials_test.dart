import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:go_router/go_router.dart';
import 'package:smart_commr/app/app.dart';
import 'package:smart_commr/core/constants/submission_state.dart';
import 'package:smart_commr/core/db/app_database.dart';
import 'package:smart_commr/core/services/campaign_crosschecks.dart';

import '../helpers/boot.dart';

/// Live vaccine accountability (BUILD_PLAN 10.2, M-REP-002).
///
/// `VIALS_EXCEED_RECEIVED` has refused an unbalanced row since 10.3 — but only at
/// Submit, which for a supervisor reconciling a cold box at the end of a long day
/// is the wrong moment to learn that two numbers do not meet. What is under test
/// here is that the same arithmetic is on screen as the boxes are filled, and that
/// it is the *same* arithmetic: a live display that disagreed with the gate would
/// teach a worker that the refusal is arbitrary.
const _document = '''
{"type":"object","title":"House-to-House Tally",
 "properties":{
   "vaccine_accountability":{"type":"array","items":{
      "type":"object",
      "properties":{"vaccine":{"type":"string"},
                    "vials_received":{"type":"integer"},
                    "vials_used":{"type":"integer"},
                    "vials_returned":{"type":"integer"}}}}},
 "render":{"contract":"rendering-v1","tool":"REP-07","mode":"sectioned",
  "title":{"en":"House-to-House Tally","ha":""},
  "sections":[
   {"id":"vaccines","label":{"en":"Vaccine accountability","ha":""},
    "fields":[
     {"id":"vaccine_accountability","widget":"repeatable_group",
      "appearance":"card_list","item_label_field":"vaccine",
      "label":{"en":"Vials per vaccine","ha":""},
      "fields":[
        {"id":"vaccine","widget":"text","label":{"en":"Vaccine","ha":""}},
        {"id":"vials_received","widget":"integer",
         "label":{"en":"Vials received","ha":""}},
        {"id":"vials_used","widget":"integer","label":{"en":"Vials used","ha":""}},
        {"id":"vials_returned","widget":"integer",
         "label":{"en":"Vials returned unused","ha":""}}
      ]}]}]}}
''';

Future<void> _openRow(
  WidgetTester tester, {
  required Map<String, Object?> row,
}) async {
  await configureReadyDevice();
  final db = GetIt.instance<AppDatabase>();
  await db.into(db.formSchemas).insert(FormSchemasCompanion.insert(
        code: 'rep07_tally',
        version: 1,
        schemaJson: _document,
        receivedAt: DateTime.now(),
      ));
  await db.into(db.submissions).insert(SubmissionsCompanion.insert(
        id: '0198f300-0000-7000-8000-0000000000bb',
        toolCode: 'rep07_tally',
        formVersion: 1,
        payloadJson: jsonEncode({'vaccine_accountability': [row]}),
        state: SubmissionState.draft.name,
        capturedAt: DateTime.utc(2026, 8, 3),
        seq: 1,
        updatedAt: DateTime.utc(2026, 8, 3),
      ));

  await tester.pumpWidget(const SmartCommrApp());
  await tester.pumpAndSettle();
  await landOnCapture(tester);
  unawaited(GetIt.instance<GoRouter>().push('/tool/rep-07'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('Vaccine accountability').last);
  await tester.pumpAndSettle();
  // Into the row's own editor, where the three boxes and the balance live.
  await tester.tap(find.text(row['vaccine']! as String));
  await tester.pumpAndSettle();
}

String? _balance(WidgetTester tester) {
  final found = find.byKey(const ValueKey('vials-balance'));
  if (found.evaluate().isEmpty) return null;
  return tester.widget<Text>(found).data;
}

/// Types into the box under a label, and does **not** leave it.
///
/// Deliberately no `unfocus()`. An earlier version called it, which made this
/// suite pass while the handset showed the balance a whole field behind: hiding the
/// keyboard on Android dismisses the IME and leaves the field focused, so
/// `onFocusChange` never fires and a worker who filled all three boxes saw a total
/// that counted the first two. `unfocus()` in a test is a gesture a worker cannot
/// make.
///
/// A counter therefore notifies on every keystroke (see `_TextFieldState._save`),
/// and this asserts that — typing alone must be enough.
Future<void> _type(WidgetTester tester, String label, String value) async {
  await tester.enterText(
      find.byType(TextFormField).at(_boxIndex(label)), value);
  await tester.pumpAndSettle();
}

int _boxIndex(String label) => switch (label) {
      'Vaccine' => 0,
      'Vials received' => 1,
      'Vials used' => 2,
      'Vials returned unused' => 3,
      _ => throw ArgumentError(label),
    };

void main() {
  setUp(() => GetIt.instance.reset());

  testWidgets('with nothing received there is nothing to reconcile',
      (tester) async {
    // An empty balance card would be furniture on a screen that is already four
    // boxes long.
    await _openRow(tester, row: {'vaccine': 'nopv2'});
    expect(_balance(tester), isNull);
  });

  testWidgets('the outstanding count falls as the boxes are filled',
      (tester) async {
    await _openRow(tester, row: {'vaccine': 'nopv2', 'vials_received': 12});
    expect(_balance(tester), '12 of 12 still unaccounted');

    await _type(tester, 'Vials used', '9');
    expect(_balance(tester), '3 of 12 still unaccounted');

    await _type(tester, 'Vials returned unused', '3');
    expect(_balance(tester), 'All 12 vials accounted for');
  });

  testWidgets('going over says by how much, before Submit is anywhere near',
      (tester) async {
    await _openRow(tester, row: {
      'vaccine': 'nopv2',
      'vials_received': 6,
      'vials_used': 5,
    });
    expect(_balance(tester), '1 of 6 still unaccounted');

    await _type(tester, 'Vials returned unused', '3');
    expect(_balance(tester), '2 more than were received');
  });

  testWidgets('the live view and the gate are the same rule', (tester) async {
    // The assertion that matters. If this card ever compared the numbers itself
    // it could drift from `VIALS_EXCEED_RECEIVED`, and a worker would learn that
    // the refusal at Submit is arbitrary. So: the boundary case where used +
    // returned exactly equals received — balanced, and *not* a violation.
    await _openRow(tester, row: {
      'vaccine': 'bopv',
      'vials_received': 2,
      'vials_used': 0,
      'vials_returned': 2,
    });
    expect(_balance(tester), 'All 2 vials accounted for');
    expect(
      checkTally(const {
        'households': [
          {'n': 1, 'children_u5': 1, 'children_immunized': 1}
        ],
        'vaccine_accountability': [
          {
            'vaccine': 'bopv',
            'vials_received': 2,
            'vials_used': 0,
            'vials_returned': 2,
          }
        ],
      }),
      isEmpty,
      reason: 'equality is balance, not excess — both sides must agree',
    );

    // One more returned than exists: the card says so, and the engine refuses it.
    await _type(tester, 'Vials returned unused', '3');
    expect(_balance(tester), '1 more than were received');
    expect(
      checkTally(const {
        'vaccine_accountability': [
          {
            'vaccine': 'bopv',
            'vials_received': 2,
            'vials_used': 0,
            'vials_returned': 3,
          }
        ],
      }).map((v) => v.code),
      contains(CrossCheckCode.vialsExceedReceived),
    );
  });
}
