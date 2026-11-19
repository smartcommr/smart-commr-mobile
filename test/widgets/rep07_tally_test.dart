import 'dart:async';
import 'dart:convert';

import 'package:drift/drift.dart' show Value;

import 'package:flutter/material.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:go_router/go_router.dart';
import 'package:smart_commr/app/app.dart';
import 'package:smart_commr/core/constants/submission_state.dart';
import 'package:smart_commr/core/db/app_database.dart';
import 'package:smart_commr/core/services/campaign_crosschecks.dart';

import '../helpers/boot.dart';

/// REP-07's tally surface (BUILD_PLAN 10.1, M-REP-001, FR-M-050).
///
/// The `counter_sequence` appearance graduates from its card-list fallback here,
/// so what is under test is the thing that makes it different from a card list:
/// one household per page, numbers assigned rather than typed, a totals bar that
/// does not scroll away, and an immunized ceiling that stops at the under-5 count
/// instead of waiting for Submit to complain.
const _tallyDocument = '''
{"type":"object","title":"House-to-House Tally",
 "properties":{
   "dip_day":{"type":"string"},
   "identifiers":{"type":"object","properties":{
      "ward":{"type":"string"},"settlement":{"type":"string"},
      "team_code":{"type":"string"},"recorder_name":{"type":"string"}}},
   "households":{"type":"array","items":{
      "type":"object",
      "properties":{"n":{"type":"integer"},
                    "children_u5":{"type":"integer","minimum":0},
                    "children_immunized":{"type":"integer","minimum":0}}}}},
 "render":{"contract":"rendering-v1","tool":"REP-07","mode":"sectioned",
  "title":{"en":"House-to-House Tally","ha":""},
  "sections":[
   {"id":"day","label":{"en":"Campaign day","ha":""},
    "fields":[
     {"id":"dip_day","widget":"reference","label":{"en":"DIP day","ha":""},
      "options":{"source":"reference","entity":"dip_day"}},
     {"id":"identifiers","widget":"group","label":{"en":"Identifiers","ha":""},
      "fields":[
        {"id":"ward","widget":"text","label":{"en":"Ward","ha":""}},
        {"id":"settlement","widget":"text","label":{"en":"Settlement","ha":""}},
        {"id":"team_code","widget":"text","label":{"en":"Team","ha":""}},
        {"id":"recorder_name","widget":"text","label":{"en":"Recorder","ha":""}}
      ]}]},
   {"id":"households","label":{"en":"Households","ha":""},
    "pictogram":"village",
    "fields":[
     {"id":"households","widget":"repeatable_group","appearance":"counter_sequence",
      "item_label_field":"n","label":{"en":"Households","ha":""},
      "fields":[
        {"id":"n","widget":"integer","label":{"en":"Household number","ha":""}},
        {"id":"children_u5","widget":"integer","appearance":"stepper",
         "label":{"en":"Children under 5","ha":""}},
        {"id":"children_immunized","widget":"integer","appearance":"stepper",
         "label":{"en":"Children immunized","ha":""}}
      ]}]}]}}
''';

/// A cached DIP day, plus the ward its plan names — the plan-derived identifiers
/// come from these two rows, not from anything the worker types.
Future<void> _seedDay(AppDatabase db) async {
  await db.into(db.refWards).insert(RefWardsCompanion.insert(
        id: const Value('ward-1'),
        code: 'W-GWAMMAJA',
        lgaCode: 'L-DALA',
        name: 'Gwammaja',
      ));
  await db.into(db.dipDays).insert(DipDaysCompanion.insert(
        id: 'day-1',
        teamId: 'T-04',
        dayDate: DateTime.utc(2026, 8, 4),
        settlement: 'Unguwar Rimi',
        planId: const Value('plan-1'),
        payloadJson: Value(jsonEncode({
          'plan': {'ward': 'ward-1', 'round_type': 'ipd', 'year': 2026}
        })),
      ));
}

Future<void> _openTally(
  WidgetTester tester, {
  List<Map<String, Object?>>? households,
  bool seedDay = false,
  /// `errors[]` as the server returned them, kept on the row the way a record
  /// withdrawn for fix-and-resubmit keeps them.
  List<Map<String, Object?>>? serverErrors,
  String section = 'Households',
  /// Stay on the section hub. Submit lives there, not inside a section, so a
  /// test about being refused has to be standing where the button is.
  bool enterSection = true,
}) async {
  await configureReadyDevice();
  final db = GetIt.instance<AppDatabase>();
  if (seedDay) await _seedDay(db);
  await db.into(db.formSchemas).insert(FormSchemasCompanion.insert(
        code: 'rep07_tally',
        version: 1,
        schemaJson: _tallyDocument,
        receivedAt: DateTime.now(),
      ));
  if (households != null) {
    // A draft as a worker would resume it — the only way to reach a household
    // sequence with a gap in it, since this surface has no delete of its own.
    await db.into(db.submissions).insert(SubmissionsCompanion.insert(
          id: '0198f100-0000-7000-8000-00000000dead',
          toolCode: 'rep07_tally',
          formVersion: 1,
          payloadJson: jsonEncode({'households': households}),
          attentionDetailJson: serverErrors == null
              ? const Value.absent()
              : Value(jsonEncode(serverErrors)),
          state: SubmissionState.draft.name,
          capturedAt: DateTime.utc(2026, 8, 3),
          seq: 1,
          updatedAt: DateTime.utc(2026, 8, 3),
        ));
  }

  await tester.pumpWidget(const SmartCommrApp());
  await tester.pumpAndSettle();
  await landOnCapture(tester);
  unawaited(GetIt.instance<GoRouter>().push('/tool/rep-07'));
  await tester.pumpAndSettle();
  if (enterSection) {
    await tester.tap(find.text(section).last);
    await tester.pumpAndSettle();
  }
}

Future<void> _openTallyWithDraft(WidgetTester tester,
        {required List<Map<String, Object?>> households}) =>
    _openTally(tester, households: households);

/// The `+` of one stepper. Addressed by the semantics label the control
/// publishes ("Children under 5 +1"), which is how an assistive technology finds
/// it too — a positional finder would silently swap the two steppers the day
/// somebody reorders them, and both take integers so nothing would fail.
Finder _plusOf(String label) => find.bySemanticsLabel('$label +1');

/// One figure in the running-totals bar, addressed by its key and its value.
///
/// Keyed rather than matched on the digits: `find.text('1')` also matches a
/// stepper's value and the "1 of 1" position line, so a digit-only assertion
/// passed even when the bar was mutated to a constant. Found by mutation-testing.
Finder _total(String slot, int value) => find.descendant(
      of: find.byKey(ValueKey('tally-total-$slot')),
      matching: find.text('$value'),
      matchRoot: true,
    );

Future<int> _queued() async {
  final db = GetIt.instance<AppDatabase>();
  final rows = await db.select(db.submissions).get();
  return rows.where((r) => r.state != SubmissionState.draft.name).length;
}

Future<Map<String, Object?>> _payload() async {
  final db = GetIt.instance<AppDatabase>();
  final row = await db.select(db.submissions).getSingle();
  return jsonDecode(row.payloadJson) as Map<String, Object?>;
}

/// Ensures the Summary accordion is open. Collapsed by default since the totals
/// bar started costing the card more screen than it was worth.
///
/// Idempotent on purpose: a test may reach for the totals more than once, and a
/// helper that toggled would close what the previous call opened.
Future<void> _openSummary(WidgetTester tester) async {
  if (find.byKey(const ValueKey('tally-total-houses')).evaluate().isNotEmpty) {
    return;
  }
  final toggle = find.byKey(const ValueKey('tally-summary-toggle'));
  await tester.ensureVisible(toggle.first);
  await tester.pumpAndSettle();
  await tester.tap(toggle.first);
  await tester.pumpAndSettle();
}

void main() {
  // Flutter builds no semantics tree until something asks for one, and the totals
  // bar is addressed by its Semantics label — without this every such finder
  // reports "found 0", which reads as a missing widget rather than a missing
  // tree. (Same gotcha as splash_test.dart.)
  late SemanticsHandle semantics;
  setUp(() {
    GetIt.instance.reset();
    semantics = TestWidgetsFlutterBinding.ensureInitialized().ensureSemantics();
  });
  tearDown(() => semantics.dispose());

  testWidgets('a tally starts empty and says what to do, not zero',
      (tester) async {
    await _openTally(tester);

    // No "0 households" and no empty card list: a bare zero on the first screen
    // of a round reads as a broken form.
    expect(find.text('Start the first household'), findsOneWidget);
    expect(find.text('Houses'), findsNothing);
  });

  testWidgets('the first household appears numbered, with a live totals bar',
      (tester) async {
    await _openTally(tester);
    await tester.tap(find.text('Start the first household'));
    await tester.pumpAndSettle();

    // Assigned, never typed — there is no box for it.
    expect(find.text('Household 1'), findsOneWidget);
    expect(find.text('1 of 1'), findsOneWidget);

    // The totals live behind the Summary accordion now — collapsed by default,
    // because the always-open bar was taking a quarter of the screen out of the
    // card below it.
    await _openSummary(tester);
    expect(find.text('Houses'), findsOneWidget);
    expect(find.text('Under 5'), findsOneWidget);
    expect(find.text('Immunized'), findsOneWidget);

    // Four under-5, three immunized.
    for (var i = 0; i < 4; i++) {
      await tester.tap(_plusOf('Children under 5'));
      await tester.pumpAndSettle();
    }
    for (var i = 0; i < 3; i++) {
      await tester.tap(_plusOf('Children immunized'));
      await tester.pumpAndSettle();
    }

    // Addressed by the bar's own Semantics label rather than by bare digit text:
    // `find.text('1')` also matches the stepper's value and the "1 of 1"
    // position line, so it passed even when the bar was mutated to a constant.
    // Found by mutation-testing this file.
    await _openSummary(tester);
    expect(_total('houses', 1), findsOneWidget);
    expect(_total('under5', 4), findsOneWidget);
    expect(_total('immunized', 3), findsOneWidget);

    final households =
        (await _payload())['households']! as List<dynamic>;
    expect(households.single, {
      'n': 1,
      'children_u5': 4,
      'children_immunized': 3,
    });
  });

  testWidgets('immunized stops at the under-5 count rather than at Submit',
      (tester) async {
    await _openTally(tester);
    await tester.tap(find.text('Start the first household'));
    await tester.pumpAndSettle();

    // Two children under 5.
    for (var i = 0; i < 2; i++) {
      await tester.tap(_plusOf('Children under 5'));
      await tester.pumpAndSettle();
    }
    // Try to immunize four. The ceiling is the under-5 count, so the last two
    // taps do nothing — the rule is enforced where it is broken.
    for (var i = 0; i < 4; i++) {
      await tester.tap(_plusOf('Children immunized'));
      await tester.pumpAndSettle();
    }

    final households = (await _payload())['households']! as List<dynamic>;
    expect((households.single as Map)['children_immunized'], 2,
        reason: 'the + must stop at children_u5, not clamp afterwards');

    // And the cross-check engine — the same rule, server-side too — agrees that
    // what was captured is clean. This is the assertion that ties the control to
    // the contract: a stepper ceiling that disagreed with the engine would let a
    // worker fill a whole round and be refused on arrival.
    expect(checkTally(await _payload()), isEmpty);
  });

  testWidgets('numbers keep counting up, and a swipe reveals the next page',
      (tester) async {
    await _openTally(tester);
    await tester.tap(find.text('Start the first household'));
    await tester.pumpAndSettle();

    // The page past the last household is the way onward, and it names the
    // household it will create so the tap is a confirmation, not a guess.
    await tester.fling(
        find.text('Household 1'), const Offset(-400, 0), 1000);
    await tester.pumpAndSettle();
    expect(find.text('Next household 2'), findsOneWidget);

    await tester.tap(find.text('Next household 2'));
    await tester.pumpAndSettle();
    expect(find.text('Household 2'), findsOneWidget);
    expect(find.text('2 of 2'), findsOneWidget);

    final households = (await _payload())['households']! as List<dynamic>;
    expect([for (final h in households) (h as Map)['n']], [1, 2]);
  });

  testWidgets('the totals bar sums every household, not the page in view',
      (tester) async {
    // The other half of the same gap: with one household, "1 house" is true of
    // both a sum and a constant. Two households with different counts is the
    // smallest case that can tell them apart.
    await _openTally(tester);
    await tester.tap(find.text('Start the first household'));
    await tester.pumpAndSettle();
    for (var i = 0; i < 3; i++) {
      await tester.tap(_plusOf('Children under 5'));
      await tester.pumpAndSettle();
    }
    await tester.tap(_plusOf('Children immunized'));
    await tester.pumpAndSettle();

    await tester.fling(find.text('Household 1'), const Offset(-400, 0), 1000);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Next household 2'));
    await tester.pumpAndSettle();
    for (var i = 0; i < 2; i++) {
      await tester.tap(_plusOf('Children under 5'));
      await tester.pumpAndSettle();
    }

    await _openSummary(tester);
    expect(_total('houses', 2), findsOneWidget);
    expect(_total('under5', 5), findsOneWidget);
    expect(_total('immunized', 1), findsOneWidget);
  });

  testWidgets('a resumed tally with a gap keeps counting past the highest number',
      (tester) async {
    // Why `highest + 1` rather than `length + 1`, which no UI path in this
    // surface can distinguish — there is no delete here, so both agree on every
    // sequence it can produce itself. A *resumed* draft is where they differ: one
    // whose households run 1, 2, 5 must offer 6, not 4. Reusing 4 would put two
    // different "household 4" in front of a reviewer comparing device to paper.
    //
    // This gap was invisible until the numbering was mutated to `length + 1` and
    // nothing failed.
    await _openTallyWithDraft(tester, households: [
      {'n': 1, 'children_u5': 2, 'children_immunized': 2},
      {'n': 2, 'children_u5': 1, 'children_immunized': 1},
      {'n': 5, 'children_u5': 3, 'children_immunized': 0},
    ]);

    expect(find.text('Household 1'), findsOneWidget);
    await _openSummary(tester);
    expect(_total('houses', 3), findsOneWidget);

    // Swipe to the end and read what the next household will be called.
    for (var i = 0; i < 3; i++) {
      await tester.fling(
          find.byType(PageView), const Offset(-400, 0), 1000);
      await tester.pumpAndSettle();
    }
    expect(find.text('Next household 6'), findsOneWidget);
  });

  testWidgets('the plan owns five identifiers, so no boxes appear for them',
      (tester) async {
    await _openTally(tester, seedDay: true, section: 'Campaign day');

    // The server re-derives these from the DIP day on approval (§7.4 note a), so
    // asking a worker to type them invites five answers that get overwritten.
    //
    // Asserted on the labels and on the input count together: a field's label is
    // a Text *above* its box, so `widgetWithText(TextFormField, …)` matches
    // nothing here even when the box is present — it would have passed for the
    // wrong reason.
    expect(find.text('Ward'), findsNothing);
    expect(find.text('Settlement'), findsNothing);
    expect(find.text('Team'), findsNothing);

    // The device-only one is untouched: it is what this device genuinely knows.
    expect(find.text('Recorder'), findsOneWidget);
    expect(find.byType(TextFormField), findsOneWidget,
        reason: 'only the recorder is the worker\'s to type');
  });

  testWidgets('picking a day shows the plan read-only and records it',
      (tester) async {
    await _openTally(tester, seedDay: true, section: 'Campaign day');

    // Nothing to show before a day is chosen — an empty card would be furniture.
    expect(find.text('From the approved plan'), findsNothing);

    await tester.tap(find.text('DIP day'));
    await tester.pumpAndSettle();
    // Labelled by date *and* settlement: a round visits several settlements, so a
    // date alone would be a guess.
    await tester.tap(find.textContaining('2026-08-04 · Unguwar Rimi').last);
    await tester.pumpAndSettle();

    expect(find.text('From the approved plan'), findsOneWidget);
    expect(find.byKey(const ValueKey('plan-ward')), findsOneWidget);
    expect(
        tester.widget<Text>(find.byKey(const ValueKey('plan-ward'))).data,
        'Gwammaja');
    expect(
        tester.widget<Text>(find.byKey(const ValueKey('plan-settlement'))).data,
        'Unguwar Rimi');
    expect(tester.widget<Text>(find.byKey(const ValueKey('plan-team'))).data,
        'T-04');

    // And it reaches the payload, so a reviewer opening the record before
    // approval sees where it came from rather than three blanks.
    final identifiers =
        (await _payload())['identifiers']! as Map<String, Object?>;
    expect(identifiers['ward'], 'Gwammaja');
    expect(identifiers['settlement'], 'Unguwar Rimi');
    expect(identifiers['team_code'], 'T-04');
    // Not invented: the plan carries a ward, not a state or an LGA.
    expect(identifiers.containsKey('state'), isFalse);
    expect(identifiers.containsKey('lga'), isFalse);
  });

  testWidgets('a violation lands on the offending household, not in a dialog',
      (tester) async {
    // The state the stepper ceiling cannot prevent: under-5 lowered *after*
    // immunized was recorded. Nothing is silently rewritten (erasing a number
    // somebody took at a door is worse than showing the two disagree), so the
    // cross-check has to say so — on the card, with the contract's own sentence.
    await _openTally(tester, enterSection: false, households: [
      {'n': 1, 'children_u5': 4, 'children_immunized': 4},
      {'n': 23, 'children_u5': 4, 'children_immunized': 5},
    ]);

    // Submit is refused, and refused with the count on screen rather than a
    // dialog that names a household the worker then has to hunt for.
    await tester.tap(find.text('Send'));
    await tester.pumpAndSettle();
    expect(await _queued(), 0, reason: 'a violating tally must not queue');

    // Then the worker opens the section and the sentence is *on the household*,
    // carrying the contract's own words — quoted in FR-M-050 and asserted by the
    // shared corpus, not written by this screen.
    await tester.tap(find.text('Households').last);
    await tester.pumpAndSettle();
    // Household 1 is clean, so its page says nothing…
    expect(find.textContaining('Immunized cannot exceed'), findsNothing);
    // …and household 23's does.
    await tester.fling(find.text('Household 1'), const Offset(-400, 0), 1000);
    await tester.pumpAndSettle();
    expect(
      find.text('Immunized cannot exceed children under 5 in household 23.'),
      findsOneWidget,
    );
  });

  testWidgets('nothing is said until Submit has been tried', (tester) async {
    // A form that scolds while it is being filled is a form people stop reading,
    // so the messages wait for `showErrors`. This was unpinned until the
    // `showErrors` guard was mutated away and no test noticed.
    await _openTally(tester, households: [
      {'n': 23, 'children_u5': 4, 'children_immunized': 5},
    ]);

    // Standing on the violating household, having pressed nothing.
    expect(find.text('Household 23'), findsOneWidget);
    expect(find.textContaining('Immunized cannot exceed'), findsNothing,
        reason: 'the sentence must wait for Submit');
  });

  testWidgets('the message names the household by its own number, not its index',
      (tester) async {
    // Household 23 sits at index 22. A message built from the position would read
    // "household 23" here by luck; one built from a gapped sequence would not.
    await _openTally(tester, enterSection: false, households: [
      {'n': 4, 'children_u5': 1, 'children_immunized': 1},
      {'n': 11, 'children_u5': 0, 'children_immunized': 2},
    ]);
    await tester.tap(find.text('Send'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Households').last);
    await tester.pumpAndSettle();
    await tester.fling(find.text('Household 4'), const Offset(-400, 0), 1000);
    await tester.pumpAndSettle();

    expect(
      find.text('Immunized cannot exceed children under 5 in household 11.'),
      findsOneWidget,
    );
    expect(find.textContaining('household 2.'), findsNothing,
        reason: 'the label is the recorded n, never the 1-based position');
  });

  testWidgets('a clean tally is not blocked by the cross-checks', (tester) async {
    // The other half: a rule that refused everything would also pass the tests
    // above.
    await _openTally(tester, enterSection: false, households: [
      {'n': 1, 'children_u5': 4, 'children_immunized': 4},
      {'n': 2, 'children_u5': 3, 'children_immunized': 0},
    ]);
    await tester.tap(find.text('Send'));
    await tester.pumpAndSettle();
    expect(await _queued(), 1, reason: 'nothing here breaks a rule');
  });

  testWidgets("the server's own refusal comes back on the field it named",
      (tester) async {
    // 10.8. A record that reached the server and was refused is, by definition,
    // one this build let through — an unknown rule, or a drift in the shared
    // cross-checks. Whatever the cause, the worker is reopening finished work and
    // needs to be shown *where*, and must not be able to send it back unchanged.
    //
    // The payload here is clean by our own engine, which is the point: without the
    // server's error there would be nothing to stop it.
    await _openTally(
      tester,
      enterSection: false,
      households: [
        {'n': 1, 'children_u5': 4, 'children_immunized': 4},
        {'n': 23, 'children_u5': 4, 'children_immunized': 4},
      ],
      serverErrors: [
        {
          'code': 'IMMUNIZED_EXCEEDS_U5',
          'path': 'households/1/children_immunized',
          'message': 'The reviewer counted four under 5 in household 23.',
        },
      ],
    );
    expect(checkTally(await _payload()), isEmpty,
        reason: 'nothing local objects, so only the server error can block');

    await tester.tap(find.text('Send'));
    await tester.pumpAndSettle();
    expect(await _queued(), 0,
        reason: 'fix-and-resubmit must not send the same fault back');

    await tester.tap(find.text('Households').last);
    await tester.pumpAndSettle();
    // On household 23, not household 1: the path names the item.
    expect(find.textContaining('The reviewer counted'), findsNothing);
    await tester.fling(find.text('Household 1'), const Offset(-400, 0), 1000);
    await tester.pumpAndSettle();
    expect(find.text('The reviewer counted four under 5 in household 23.'),
        findsOneWidget);
  });

  testWidgets('an empty tally is refused by the shared rule, not by this screen',
      (tester) async {
    // The gate belongs to the cross-check engine (M-REP-002) rather than to the
    // capture surface, so this pins where the refusal comes from: a UI-only
    // guard would be the kind that drifts from the server's.
    await _openTally(tester);
    expect(checkTally(const {'households': []}).single.code,
        CrossCheckCode.noHouseholds);
  });
}
