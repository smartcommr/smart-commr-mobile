import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:go_router/go_router.dart';
import 'package:smart_commr/app/app.dart';
import 'package:smart_commr/core/constants/submission_state.dart';
import 'package:smart_commr/core/db/app_database.dart';
import 'package:smart_commr/core/services/campaign_crosschecks.dart';
import 'package:smart_commr/core/widgets/big_primary_button.dart';

import '../helpers/boot.dart';

/// REP-07 v2 — the campaign day as a workspace (BUILD_PLAN phase 26, M-REP-010).
///
/// Driven against the PUBLISHED v2 document from the vendored corpus, not an
/// inline copy: what is under test is that the children-driven counter sequence
/// renders whatever cards the backend shipped — six steppers, the NC-1 reason
/// unfolding only once a child was missed, the derived mark on the card, a second
/// counter sequence for sites with a select in it, and the day summary tile.
String _corpusDocument() =>
    File('test/golden/rendering/documents/rep07_tally.v2.json').readAsStringSync();

Future<void> _openTally(
  WidgetTester tester, {
  Map<String, Object?>? draft,
  String? section,
}) async {
  await configureReadyDevice();
  final db = GetIt.instance<AppDatabase>();
  await db.into(db.formSchemas).insert(FormSchemasCompanion.insert(
        code: 'rep07_tally',
        version: 2,
        schemaJson: _corpusDocument(),
        receivedAt: DateTime.now(),
      ));
  if (draft != null) {
    await db.into(db.submissions).insert(SubmissionsCompanion.insert(
          id: '0198f100-0000-7000-8000-00000000d0d0',
          toolCode: 'rep07_tally',
          formVersion: 2,
          payloadJson: jsonEncode(draft),
          state: SubmissionState.draft.name,
          capturedAt: DateTime.utc(2026, 9, 19),
          seq: 1,
          updatedAt: DateTime.utc(2026, 9, 19),
          projectId: const Value.absent(),
        ));
  }
  await tester.pumpWidget(const SmartCommrApp());
  await tester.pumpAndSettle();
  await landOnCapture(tester);
  unawaited(GetIt.instance<GoRouter>().push('/tool/rep-07'));
  await tester.pumpAndSettle();
  if (section != null) {
    // The hub is a lazy ListView: the later tiles (Revisits, End of day, Day
    // summary) are not built until scrolled to.
    if (find.text(section).evaluate().isEmpty) {
      await tester.scrollUntilVisible(find.text(section), 200,
          scrollable: find.byType(Scrollable).first);
      await tester.pumpAndSettle();
    }
    await tester.tap(find.text(section).last);
    await tester.pumpAndSettle();
  }
}

Finder _plusOf(String label) => find.bySemanticsLabel('$label +1');

Finder _total(String slot, int value) => find.descendant(
      of: find.byKey(ValueKey('tally-total-$slot')),
      matching: find.text('$value'),
      matchRoot: true,
    );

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
  late SemanticsHandle semantics;
  setUp(() {
    GetIt.instance.reset();
    semantics = TestWidgetsFlutterBinding.ensureInitialized().ensureSemantics();
  });
  tearDown(() => semantics.dispose());

  testWidgets('the v2 card carries six steppers and unfolds the reason once a child is missed',
      (tester) async {
    await _openTally(tester, section: 'House to house');
    await tester.tap(find.text('Start the first household'));
    await tester.pumpAndSettle();

    for (final label in [
      'Children under 5',
      'Children immunized',
      'ZDI 0–11 months',
      'ZDI 12–59 months',
      'Children absent',
      'Non-compliant children',
    ]) {
      expect(_plusOf(label), findsOneWidget, reason: '$label is a stepper on the v2 card');
    }
    // Nothing about reasons until a child was missed (contract §6 on the card),
    // and the paper's sign for a card with no under-5s yet is "—".
    expect(find.text('Reason absent'), findsNothing);
    expect(find.descendant(of: find.byKey(const ValueKey('tally-mark')), matching: find.text('—')), findsOneWidget);

    for (var i = 0; i < 3; i++) {
      await tester.tap(_plusOf('Children under 5'));
      await tester.pumpAndSettle();
    }
    await tester.tap(_plusOf('Children immunized'));
    await tester.pumpAndSettle();
    // Six steppers do not fit the 600 px test viewport: the card scrolls, and a tap
    // on a control below the fold would land on nothing (the test's own gotcha,
    // not the worker's — a phone shows the whole card or scrolls it by thumb).
    await tester.ensureVisible(_plusOf('Children absent'));
    await tester.pumpAndSettle();
    await tester.tap(_plusOf('Children absent'));
    await tester.pumpAndSettle();

    // The NC-1 reason and the head of household appear on the card, there and then.
    expect(find.text('Reason absent'), findsOneWidget);
    expect(find.text('Household head'), findsOneWidget);
    // And the paper's sign beside the number, derived: R — a revisit is due.
    expect(find.descendant(of: find.byKey(const ValueKey('tally-mark')), matching: find.text('R')), findsOneWidget);
    // The totals bar has a slot per stepper.
    await _openSummary(tester);
    expect(_total('houses', 1), findsOneWidget);
    expect(_total('under5', 3), findsOneWidget);
    expect(_total('children_absent', 1), findsOneWidget);

    final households = (await _payload())['households']! as List<dynamic>;
    final card = households.single as Map;
    expect(card['children_absent'], 1);
    expect(card['zero_dose_0_11'], 0);
    // Immunized is still capped at under-5 by the document's max_field.
    await tester.ensureVisible(_plusOf('Children immunized'));
    await tester.pumpAndSettle();
    for (var i = 0; i < 5; i++) {
      await tester.tap(_plusOf('Children immunized'));
      await tester.pumpAndSettle();
    }
    expect(((await _payload())['households']! as List).single['children_immunized'], 3);
  });

  testWidgets('out-of-house sites are a second counter sequence with a site type on the card',
      (tester) async {
    await _openTally(tester, section: 'Out of house (marks)');
    await tester.tap(find.text('Record the first site'));
    await tester.pumpAndSettle();

    expect(find.text('Site 1'), findsOneWidget);
    expect(find.text('Type of site'), findsOneWidget);
    await _openSummary(tester);
    expect(find.text('Sites'), findsWidgets);
    for (var i = 0; i < 3; i++) {
      await tester.tap(_plusOf('Children immunized here'));
      await tester.pumpAndSettle();
    }
    await _openSummary(tester);
    expect(_total('immunized', 3), findsOneWidget);
    final sites = (await _payload())['out_of_house_sites']! as List<dynamic>;
    expect((sites.single as Map)['children_immunized'], 3);
    expect((sites.single as Map)['n'], 1);
  });

  testWidgets('the day summary tile shows the paper\'s totals before Submit', (tester) async {
    await _openTally(
      tester,
      draft: {
        'households': [
          {'n': 1, 'children_u5': 4, 'children_immunized': 4, 'zero_dose_0_11': 1},
          {'n': 2, 'children_u5': 2, 'children_immunized': 1, 'children_absent': 1, 'absent_reason_code': 'farm'},
        ],
        'out_of_house_sites': [
          {'n': 1, 'site_type': 'school', 'children_immunized': 6},
        ],
        'revisits': [
          {'household_number': '2', 'revisited': 'yes', 'revisit_date': '2026-09-19', 'children_immunized_on_revisit': 1},
        ],
      },
      section: 'Day summary',
    );
    expect(find.text("Today's tally"), findsOneWidget);
    expect(find.byKey(const ValueKey('day-summary-Households visited')), findsOneWidget);
    expect(find.descendant(of: find.byKey(const ValueKey('day-summary-Households visited')), matching: find.text('2'), matchRoot: true), findsOneWidget);
    expect(find.descendant(of: find.byKey(const ValueKey('day-summary-Children immunized')), matching: find.text('5'), matchRoot: true), findsOneWidget);
    expect(find.descendant(of: find.byKey(const ValueKey('day-summary-Immunized outside the home (marks)')), matching: find.text('6'), matchRoot: true), findsOneWidget);
    expect(find.textContaining('1 found · 1 resolved · 0 pending'), findsOneWidget);
    // The same draft is clean for the shared engine — the summary never shows numbers the gate would refuse.
    expect(checkTally(await _payload()), isEmpty);
  });

  testWidgets('the section hub counts what each list section holds', (tester) async {
    await _openTally(
      tester,
      draft: {
        'households': [
          {'n': 1, 'children_u5': 1, 'children_immunized': 1},
          {'n': 2, 'children_u5': 1, 'children_immunized': 1},
          {'n': 3, 'children_u5': 1, 'children_immunized': 1},
        ],
      },
    );
    expect(find.text('3 entries'), findsOneWidget);
  });

  testWidgets('the card box never runs under the action bar', (tester) async {
    // The guard behind the reported "House to house does not scroll": the page
    // box used to be capped at 78% of the *whole screen*, counting the status
    // bar, app bar, totals bar and the Next bar as usable. On a handset that put
    // the bottom of the box underneath the Next button, and whatever sat in the
    // overhang could not be reached — the card scrolls its own content, but its
    // last pixels were never on screen to scroll to.
    //
    // Asserted as geometry rather than as a gesture, because it holds whatever
    // the document declares and however long the labels are: the box has to end
    // above the action bar, full stop.
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 2.75;
    addTearDown(tester.view.reset);

    await _openTally(tester, section: 'House to house');
    await tester.tap(find.text('Start the first household'));
    await tester.pumpAndSettle();

    final viewport =
        tester.view.physicalSize.height / tester.view.devicePixelRatio;
    final box = tester.getRect(find.byType(PageView));
    final actionBar = tester.getRect(find.byType(BottomActionBar));

    expect(box.bottom, lessThanOrEqualTo(actionBar.top),
        reason: 'the card box must end above the Next bar, not behind it');
    expect(box.bottom, lessThanOrEqualTo(viewport),
        reason: 'and inside the screen');
  });

  testWidgets('a thumb drag reaches the bottom of a tall household card',
      (tester) async {
    // Reported from a handset: the House-to-house section "does not scroll to
    // show all items on the page".
    //
    // Two things hid this. The viewport — every other test here runs tall
    // enough that the card never overflows — and `ensureVisible`, which scrolls
    // *programmatically* and so proves nothing about a thumb. The existing test
    // above even writes the assumption down: "a phone shows the whole card or
    // scrolls it by thumb". That is the claim under test, and it is a drag, not
    // an `ensureVisible`, that tests it.
    //
    // The card is a SingleChildScrollView inside a PageView inside the
    // section's own ListView — two vertical scrollables with a horizontal one
    // between them — so which of them a vertical drag reaches is the question.
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 2.75;
    addTearDown(tester.view.reset);

    await _openTally(tester, section: 'House to house');
    await tester.tap(find.text('Start the first household'));
    await tester.pumpAndSettle();

    // Unfold the card to its full height: a missed child brings the household
    // head, the street and the reason with it. This is the card a worker
    // actually fills on a non-compliant house, and the one that overflows.
    for (final label in ['Children under 5', 'Children absent']) {
      await tester.ensureVisible(_plusOf(label));
      await tester.pumpAndSettle();
      await tester.tap(_plusOf(label));
      await tester.pumpAndSettle();
    }
    expect(find.text('Reason absent'), findsOneWidget,
        reason: 'the card is now at its tall shape');

    final last = find.text('Location / street');
    expect(last, findsOneWidget, reason: 'built — the question is reach');

    final viewport =
        tester.view.physicalSize.height / tester.view.devicePixelRatio;
    final before = tester.getRect(last);

    // The gesture a worker makes: a thumb on the card, dragged up.
    // Drag from a point that is genuinely inside the card. Using a finder's
    // centre does not work here: a control scrolled below the fold reports a
    // position outside the viewport, so `drag` derives an offset that misses
    // and silently does nothing — which looks exactly like a card that will not
    // scroll, and cost an afternoon before the hit-test warning was read.
    final box = tester.getRect(find.byType(PageView));
    await tester.dragFrom(box.center, const Offset(0, -300));
    await tester.pumpAndSettle();

    final after = tester.getRect(last);
    expect(after.top, lessThan(before.top),
        reason: 'dragging on the card must move the card');
    expect(after.bottom, lessThanOrEqualTo(viewport),
        reason: 'and must bring the last control onto the screen');
  });
}
