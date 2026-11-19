import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:smart_commr/app/app.dart';
import 'package:smart_commr/core/constants/tools.dart';
import 'package:smart_commr/core/db/app_database.dart';

import '../helpers/boot.dart';

/// The campaign context gate (BUILD_PLAN 10.6, M-REP-004).
///
/// REP-07 (tally) and REP-06 (non-compliance) are the only tools in this app that
/// are *hidden* rather than explained when unavailable, so the rule deserves its
/// own test rather than a line in the filter suite.
///
/// Since phase 19 they are no longer alone in Reporting: the weekly, monthly and
/// activity reports (REP-01/02/05) are ordinary project-scoped captures and are
/// **never** DIP-gated, so the section is populated all year. Weekly and monthly
/// have since gained a gate of their own — `optIn`, off until Settings turns it
/// on (`opt_in_tools_test.dart`) — which is why the tiles this suite reaches for
/// are REP-05's. The empty state that used to explain an empty Reporting tab
/// is therefore unreachable for it, and these tests pin that the reports show
/// with or without a plan day while the campaign pair still comes and goes.
///
/// The reason they are hidden: a DIP gate is temporary and true of most days for
/// most users — campaign execution is a fraction of the year — so two permanently
/// disabled tiles would sit in Reporting for eleven months explaining an absence.
/// `supervisorOnly` is the opposite (permanent, so a tile that teaches it once is
/// worth keeping) and stays visible.
///
/// **What "approved" means here.** Nothing in the local schema records it, and
/// nothing needs to: `DIPService.inbox_payload` filters `status=APPROVED` server
/// side — "unapproved plans never leave the web" — so a cached day *is* an
/// approved day. That is a contract fact worth pinning in a comment, because the
/// obvious future "improvement" is to add an `approved` column and check it,
/// which would gate on a field the server never sends.
Future<void> _insertDay(AppDatabase db, {String id = 'day-1'}) =>
    db.into(db.dipDays).insert(DipDaysCompanion.insert(
          id: id,
          teamId: 'TEAM-04',
          dayDate: DateTime.now().add(const Duration(days: 1)),
          settlement: 'Kofar Gabas',
          planId: const Value('plan-1'),
        ));

void main() {
  group('the rule itself, without a widget', () {
    test('gated tools are filtered only while no day is cached', () {
      // `showOptIn: true` throughout, so this test sees the DIP gate alone —
      // REP-01/02 are hidden by a *different* gate (`optIn`, the Settings
      // switch) and `opt_in_tools_test.dart` owns that one.
      final withoutDay = visibleToolsIn(ToolCategory.reporting,
          hasDipDay: false, showOptIn: true);
      final withDay = visibleToolsIn(ToolCategory.reporting,
          hasDipDay: true, showOptIn: true);

      expect(withoutDay.map((t) => t.code),
          containsAll(['REP-01', 'REP-02', 'REP-05']),
          reason: 'the field reports are filed whether or not a campaign runs');
      expect(withoutDay.map((t) => t.code), isNot(contains('REP-07')));
      expect(withoutDay.map((t) => t.code), isNot(contains('REP-06')));
      expect(withDay.map((t) => t.code),
          containsAll(['REP-01', 'REP-02', 'REP-05', 'REP-07', 'REP-06']));
    });

    test('nothing else is affected by the gate', () {
      // A regression guard with a specific failure in mind: marking another tool
      // `dipGated` by accident would make it vanish for every worker outside a
      // campaign, and the tool would simply not be there — no error, no tile, no
      // clue. Cheap to assert, invisible if it breaks.
      for (final category in ToolCategory.values) {
        if (category == ToolCategory.reporting) continue;
        expect(
          visibleToolsIn(category, hasDipDay: false, showOptIn: true),
          equals(toolsIn(category)),
          reason: '$category must not depend on the DIP schedule',
        );
      }
    });
  });

  group('on the grid', () {
    setUp(() => GetIt.instance.reset());

    // Five Reporting tiles no longer fit an 800×600 viewport under the two
    // sections above them, and a sliver grid does not build what is off-screen —
    // so the walk-through runs on a tall, phone-width screen. Width matters: the
    // two-column tiles scale with it, and at 1200 dp seventeen tiles overrun even
    // 4000 dp before the Reporting header is reached.
    Future<void> tall(WidgetTester tester) async {
      tester.view.physicalSize = const Size(600, 6000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
    }

    testWidgets('with no approved day, Reporting shows the activity report and hides the campaign pair',
        (tester) async {
      await tall(tester);
      await configureReadyDevice();
      await tester.pumpWidget(const SmartCommrApp());
      await tester.pumpAndSettle();
      await landOnCapture(tester);

      // The section is there — the activity report keeps it populated — and the
      // two DIP-gated tiles are not: hidden, not disabled, exactly as before.
      //
      // Weekly and monthly are absent for an unrelated reason: they are
      // `optIn` and this device has never turned them on. Asserted here so a
      // regression in *either* gate lands on a test that names which one.
      expect(find.text('Activity Report'), findsOneWidget);
      expect(find.text('Weekly Report'), findsNothing);
      expect(find.text('Monthly Report'), findsNothing);
      expect(find.text('House-to-House Tally'), findsNothing);
      expect(find.text('Revisit Tracking'), findsNothing);
    });

    testWidgets('filtering to Reporting shows the reports, not the campaign explanation',
        (tester) async {
      await tall(tester);
      await configureReadyDevice();
      await tester.pumpWidget(const SmartCommrApp());
      await tester.pumpAndSettle();
      await landOnCapture(tester);

      await tester.tap(find.text('Reporting').first);
      await tester.pumpAndSettle();

      // The "no campaign plan yet" empty state explained an *empty* Reporting tab.
      // The tab is not empty any more, so the explanation must not appear over
      // three perfectly usable tiles.
      expect(find.text('Activity Report'), findsOneWidget);
      expect(find.text('No campaign plan yet'), findsNothing);
      expect(find.text('House-to-House Tally'), findsNothing);
    });

    testWidgets('a cached day reveals both tools', (tester) async {
      await tall(tester);
      await configureReadyDevice();
      await _insertDay(GetIt.instance<AppDatabase>());

      await tester.pumpWidget(const SmartCommrApp());
      await tester.pumpAndSettle();
      await landOnCapture(tester);

      await tester.tap(find.text('Reporting').first);
      await tester.pumpAndSettle();

      expect(find.text('House-to-House Tally'), findsOneWidget);
      expect(find.text('Revisit Tracking'), findsOneWidget);
      expect(find.text('No campaign plan yet'), findsNothing);
      // Beside the reports, not instead of them.
      expect(find.text('Activity Report'), findsOneWidget);
    });

    testWidgets('a day that lands mid-session appears without leaving the tab',
        (tester) async {
      // The case the gate would fail at silently: a worker pulls to sync, the
      // plan arrives, and the tile they were looking for stays missing until they
      // navigate away and back. Reading the gate on the same lifecycle as the
      // drafts is what prevents it, so this pins the lifecycle rather than the
      // rule.
      await tall(tester);
      await configureReadyDevice();
      await tester.pumpWidget(const SmartCommrApp());
      await tester.pumpAndSettle();
      await landOnCapture(tester);

      await tester.tap(find.text('Reporting').first);
      await tester.pumpAndSettle();
      expect(find.text('House-to-House Tally'), findsNothing);

      // The plan arrives the way a sync would deliver it.
      await _insertDay(GetIt.instance<AppDatabase>(), id: 'day-2');

      // Pull-to-sync: the grid's own refresh path, which re-reads the gate. The
      // drag has to clear RefreshIndicator's trigger, a quarter of the viewport —
      // and this viewport is 6000 dp tall so five tiles can be built at once.
      await tester.fling(
          find.text('Activity Report'), const Offset(0, 1800), 1000);
      await tester.pumpAndSettle();

      expect(find.text('House-to-House Tally'), findsOneWidget);
    });
  });
}
